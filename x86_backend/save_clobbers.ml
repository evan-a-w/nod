open! Core
open! Import
open! Common
open Ir

let default_clobbers =
  let callee_saved =
    Reg.callee_saved ~call_conv:Call_conv.Default X86_reg.Class.I64
    @ Reg.callee_saved ~call_conv:Call_conv.Default X86_reg.Class.F64
    |> Reg.Set.of_list
  in
  let all_physical =
    List.filter_map Reg.all_physical ~f:Util.should_save |> Reg.Set.of_list
  in
  Core.Set.diff all_physical callee_saved
;;

let regs_to_save ~state ~call_fn ~live_across_call =
  let callee_clobbers =
    match call_fn with
    | Some fn ->
      (match Core.Map.find state fn with
       | Some (state : Calc_clobbers.t) -> state.clobbers
       | None -> default_clobbers)
    | None -> default_clobbers
  in
  (* TODO: I think this is fine to not filter for [should_save], because the phys calc liveness turns defs into the should save defs etc. This isn't that obvious though *)
  Core.Set.to_list (Core.Set.inter callee_clobbers live_across_call)
;;

let rec find_following_call
  ~(start : int)
  ~(len : int)
  ~(instructions : ('var, 'block) Nod_ir.Ir.t Nod_vec.t)
  =
  if Int.(start >= len)
  then None
  else (
    match Nod_vec.get instructions start with
    | X86 (CALL { callee; _ }) ->
      (match callee with
       | X86_ir.Call_callee.Direct fn -> Some (start, Some fn)
       | X86_ir.Call_callee.Indirect _ -> Some (start, None))
    | _ -> find_following_call ~start:(start + 1) ~len ~instructions)
;;

let save_and_restore_in_prologue_and_epilogue
  ~fn_state_by_name
  ~(state : Calc_clobbers.t String.Map.t)
  (functions : Function.t String.Map.t)
  =
  (* Insert the clobber stuff and stack management in prologue and epilogue *)
  Core.Map.iteri state ~f:(fun ~key:name ~data:{ to_restore; clobbers = _ } ->
    let fn = Core.Map.find_exn functions name in
    let prologue = Option.value_exn fn.prologue in
    let epilogue = Option.value_exn fn.epilogue in
    let () = Breadcrumbs.frame_pointer_omission in
    (* always restore RBP (so just remove it here, and we push it below anyway) *)
    let to_restore =
      Core.Set.to_list (Core.Set.remove to_restore Reg.rbp)
      |> List.filter_map ~f:Util.should_save
    in
    fn.bytes_for_clobber_saves <- List.length to_restore * 8;
    (* align to 16 bytes *)
    fn.bytes_for_padding
    <- (let m =
          ((* 8 bytes for return address on stack, 8 for rbp (ofc 16 is redundant, but for clarity) *)
           8
           + 8
           + fn.bytes_for_spills
           + fn.bytes_statically_alloca'd
           + fn.bytes_for_clobber_saves)
          mod 16
        in
        if Int.(m = 0) then 0 else 16 - m);
    let extra_bytes_after_callee_saves =
      fn.bytes_for_spills + fn.bytes_statically_alloca'd + fn.bytes_for_padding
    in
    let fn_state = Core.Map.find_exn fn_state_by_name name in
    let to_value = Fn_state.value_ir fn_state in
    let () =
      (* change prologue *)
      let new_prologue : (Value_state.t, Block.t) Nod_ir.Ir.t Nod_vec.t =
        Nod_vec.create ()
      in
      Nod_vec.push new_prologue (to_value (X86 (push (Reg Reg.rbp))));
      Nod_vec.push
        new_prologue
        (to_value (X86 (mov (Reg Reg.rbp) (Reg Reg.rsp))));
      List.iter to_restore ~f:(fun reg ->
        Nod_vec.push new_prologue (to_value (X86 (push (Reg reg)))));
      if Int.(extra_bytes_after_callee_saves > 0)
      then
        Nod_vec.push
          new_prologue
          (to_value
             (X86
                (X86_ir.sub
                   (Reg Reg.rsp)
                   (Imm (extra_bytes_after_callee_saves |> Int64.of_int)))));
      Nod_vec.append
        new_prologue
        (Instr_state.to_ir_list (Block.instructions prologue) |> Nod_vec.of_list);
      Fn_state.replace_irs
        fn_state
        ~block:prologue
        ~irs:(Nod_vec.to_list new_prologue)
    in
    let () =
      (* change epilogue *)
      let new_epilogue =
        Instr_state.to_ir_list (Block.instructions epilogue) |> Nod_vec.of_list
      in
      Nod_vec.push
        new_epilogue
        (to_value
           (X86
              (X86_ir.sub
                 (* sub rbp first, because we don't want rsp to be above places we care about in case the os clobbers them *)
                 (Reg Reg.rbp)
                 (Imm (fn.bytes_for_clobber_saves |> Int64.of_int)))));
      Nod_vec.push
        new_epilogue
        (to_value (X86 (mov (Reg Reg.rsp) (Reg Reg.rbp))));
      List.rev to_restore
      |> List.iter ~f:(fun reg ->
        Nod_vec.push new_epilogue (to_value (X86 (pop reg))));
      Nod_vec.push new_epilogue (to_value (X86 (pop Reg.rbp)));
      Fn_state.replace_irs
        fn_state
        ~block:epilogue
        ~irs:(Nod_vec.to_list new_epilogue)
    in
    ())
;;

let save_and_restore_around_calls
  (type a)
  (module Calc_liveness : Calc_liveness.S
    with type Liveness_state.t = a
     and type Arg.t = Reg.t)
  ~fn_state
  ~state
  ~(liveness_state : a)
  (block : Block.t)
  =
  let open Calc_liveness in
  let block_state = Liveness_state.block_liveness liveness_state block in
  let instructions =
    Instr_state.to_ir_list (Block.instructions block) |> Nod_vec.of_list
  in
  let to_value = Fn_state.value_ir fn_state in
  let len = Nod_vec.length instructions in
  let new_instructions : (Value_state.t, Block.t) Nod_ir.Ir.t Nod_vec.t =
    Nod_vec.create ()
  in
  let pending = Stack.create () in
  let rec loop idx =
    if Int.(idx >= len)
    then ()
    else (
      let ir = Nod_vec.get instructions idx in
      (match ir with
       | Nod_ir.Ir.X86 Save_clobbers ->
         let call_idx, call_fn =
           match find_following_call ~start:(idx + 1) ~len ~instructions with
           | Some call_info -> call_info
           | None -> failwith "Save_clobbers without following CALL"
         in
         let liveness_at_call = Nod_vec.get block_state.instructions call_idx in
         let call_defs =
           match var_ir (Nod_vec.get instructions call_idx) with
           | Nod_ir.Ir.X86 call_ir -> X86_ir.reg_defs call_ir |> Reg.Set.of_list
           | _ -> failwith "expected x86 call after Save_clobbers"
         in
         let live_across_call =
           Core.Set.inter
             (Liveness.live_in' liveness_at_call |> Reg.Set.of_list)
             (Liveness.live_out' liveness_at_call |> Reg.Set.of_list)
           |> fun regs -> Core.Set.diff regs call_defs
         in
         let regs =
           regs_to_save
             ~state
             ~call_fn
             ~live_across_call
         in
         let sub_for_align =
           (* Keep call sites 16-byte aligned after pushing saved clobbers.
              The call lowering pass handles argument pushes assuming this
              save/restore wrapper leaves RSP aligned. *)
           let m = List.length regs * 8 mod 16 in
           if Int.(m = 0) then 0 else 16 - m
         in
         Stack.push pending (regs, sub_for_align);
         if Int.(sub_for_align <> 0)
         then
           Nod_vec.push
             new_instructions
             (to_value
                (Nod_ir.Ir.X86
                   (X86_ir.sub (Reg Reg.rsp) (Imm (Int64.of_int sub_for_align)))));
         List.iter regs ~f:(fun reg ->
           Nod_vec.push
             new_instructions
             (to_value (Nod_ir.Ir.X86 (push (Reg reg)))))
       | Nod_ir.Ir.X86 Restore_clobbers ->
         let regs, sub_for_align =
           match Stack.pop pending with
           | Some regs -> regs
           | None -> failwith "Restore_clobbers without matching save"
         in
         List.iter (List.rev regs) ~f:(fun reg ->
           Nod_vec.push new_instructions (to_value (Nod_ir.Ir.X86 (pop reg))));
         if Int.(sub_for_align <> 0)
         then
           Nod_vec.push
             new_instructions
             (to_value
                (Nod_ir.Ir.X86
                   (X86_ir.add (Reg Reg.rsp) (Imm (Int64.of_int sub_for_align)))))
       | _ -> Nod_vec.push new_instructions ir);
      loop (idx + 1))
  in
  loop 0;
  if not (Stack.is_empty pending)
  then failwith "Unbalanced Save_clobbers markers";
  Fn_state.replace_irs fn_state ~block ~irs:(Nod_vec.to_list new_instructions);
  match (Block.terminal block).Instr_state.ir with
  | Nod_ir.Ir.X86 Save_clobbers | Nod_ir.Ir.X86 Restore_clobbers ->
    failwith "unexpected save/restore marker in terminal"
  | _ -> ()
;;

let process ~fn_state_by_name (functions : Function.t String.Map.t) =
  let state = Calc_clobbers.init_state functions in
  save_and_restore_in_prologue_and_epilogue ~fn_state_by_name ~state functions;
  Core.Map.iteri functions ~f:(fun ~key:name ~data:fn ->
    let fn_state = Core.Map.find_exn fn_state_by_name name in
    let reg_numbering = Reg_numbering.create fn.root in
    let (module Calc_liveness) = Calc_liveness.phys ~reg_numbering in
    let liveness_state = Calc_liveness.Liveness_state.create ~root:fn.root in
    Block.iter
      fn.root
      ~f:
        (save_and_restore_around_calls
           (module Calc_liveness)
           ~fn_state
           ~state
           ~liveness_state);
    let alloca_offset =
      ref
        (fn.bytes_for_clobber_saves + fn.bytes_for_padding + fn.bytes_for_spills)
    in
    Block.iter fn.root ~f:(fun block ->
      let map_ir ir =
        let ir = Nod_ir.Ir.map_vars ir ~f:Value_state.var in
        let ir =
          match ir with
          | X86 (ALLOCA (dest, i)) ->
            alloca_offset := !alloca_offset + Int64.to_int_exn i;
            (match dest with
             | Reg _ ->
               Ir.x86_terminal
                 ([ mov dest (Reg Reg.rbp) ]
                  @ [ X86_ir.sub dest (Imm (Int64.of_int !alloca_offset)) ])
             | _ -> failwith "alloca dest must be a register")
          | ir -> ir
        in
        let ir =
          Ir.map_x86_operands ir ~f:(function
            | Spill_slot i ->
              let offset =
                -(fn.bytes_for_padding
                  + fn.bytes_for_clobber_saves
                  + ((i + 1) * 8))
              in
              Mem (Reg.rbp, offset)
            | x -> x)
        in
        Fn_state.value_ir fn_state ir
      in
      let instructions =
        Instr_state.to_ir_list (Block.instructions block) |> List.map ~f:map_ir
      in
      Fn_state.replace_irs fn_state ~block ~irs:instructions;
      Fn_state.replace_terminal_ir
        fn_state
        ~block
        ~with_:(map_ir (Block.terminal block).Instr_state.ir)));
  functions
;;
