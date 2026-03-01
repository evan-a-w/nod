open! Core

module Ir = Nod_core.Ir
module Type = Nod_common.Type
module Typed_var = Nod_common.Typed_var
module Fn_state = Nod_core.Fn_state
module Block = Nod_core.Block
module Function = Nod_ir.Function

let make_fn ~fn_state ~name ~args ~root =
  Fn_state.set_block_args fn_state ~block:root ~args:(Nod_vec.of_list args);
  Block.set_dfs_id root (Some 0);
  Function.create ~name ~args ~root
;;

let mk_block fn_state ~id_hum ~terminal =
  Block.create
    ~id_hum
    ~terminal:
      (Fn_state.alloc_instr fn_state ~ir:(Fn_state.value_ir fn_state terminal))
;;

let mk_block_with_instrs fn_state ~id_hum ~terminal ~instrs =
  let block = mk_block fn_state ~id_hum ~terminal in
  List.iter instrs ~f:(fun ir ->
    Fn_state.append_ir fn_state ~block ~ir:(Fn_state.value_ir fn_state ir));
  block
;;

let sanitize_identifier s =
  let sanitized =
    String.filter_map s ~f:(fun c ->
      match c with
      | 'A' .. 'Z' -> Some (Char.lowercase c)
      | 'a' .. 'z' | '0' .. '9' | '_' -> Some c
      | _ -> Some '_')
  in
  let sanitized = if String.is_empty sanitized then "_" else sanitized in
  if Char.is_digit sanitized.[0] then "_" ^ sanitized else sanitized
;;

let order_blocks root =
  let idx_by_block = Block.Table.create () in
  let blocks = Nod_vec.create () in
  let try_push block =
    let idx = Nod_vec.length blocks in
    match Hashtbl.add idx_by_block ~key:block ~data:idx with
    | `Duplicate -> ()
    | `Ok -> Nod_vec.push blocks block
  in
  let seen = Block.Hash_set.create () in
  let q = Queue.of_list [ root ] in
  let rec go () =
    match Queue.dequeue q with
    | None -> ()
    | Some block ->
      (match Hash_set.mem seen block with
       | true -> go ()
       | false ->
         Hash_set.add seen block;
         try_push block;
         Nod_vec.iter (Block.children block) ~f:(fun child ->
           if Nod_vec.length (Block.parents child) = 1
              && not (Hashtbl.mem idx_by_block child)
           then try_push child);
         Nod_vec.iter (Block.children block) ~f:(Queue.enqueue q);
         go ())
  in
  go ();
  idx_by_block, blocks
;;

let () =
  let slot = Typed_var.create ~name:"slot" ~type_:Type.Ptr in
  let old = Typed_var.create ~name:"old" ~type_:Type.I64 in
  let ok = Typed_var.create ~name:"ok" ~type_:Type.I64 in
  let fn_state = Fn_state.create () in
  let root =
    mk_block_with_instrs
      fn_state
      ~id_hum:"%root"
      ~terminal:(Ir.return (Ir.Lit_or_var.Var ok))
      ~instrs:
        [ Ir.alloca { dest = slot; size = Ir.Lit_or_var.Lit 8L }
        ; Ir.atomic_cmpxchg
            { dest = old
            ; success = ok
            ; addr = Ir.Mem.address (Ir.Lit_or_var.Var slot)
            ; expected = Ir.Lit_or_var.Lit 1L
            ; desired = Ir.Lit_or_var.Lit 2L
            ; success_order = Ir.Memory_order.Acq_rel
            ; failure_order = Ir.Memory_order.Acquire
            }
        ]
  in
  let fn = make_fn ~fn_state ~name:"root" ~args:[] ~root in
  let functions = String.Map.of_alist_exn [ "root", fn ] in
  let compiled = Nod_x86_backend.X86_backend.compile functions in
  let fn = Map.find_exn compiled "root" in
  let sanitized_name = sanitize_identifier "root" in
  let global_prefix = "" in
  let fn_label_base = global_prefix ^ sanitized_name in
  let used_labels = String.Hash_set.create () in
  let ensure_unique label =
    let rec loop attempt =
      if attempt > 10000 then failwith "ensure_unique: too many attempts";
      let candidate =
        if attempt = 0 then label else sprintf "%s_%d" label attempt
      in
      prerr_endline
        ("script ensure_unique candidate=" ^ candidate ^ " attempt="
         ^ Int.to_string attempt);
      if Hash_set.mem used_labels candidate
      then loop (attempt + 1)
      else (
        Hash_set.add used_labels candidate;
        candidate)
    in
    loop 0
  in
  let fn_label = ensure_unique fn_label_base in
  let _idx_by_block, blocks = order_blocks fn.root in
  prerr_endline ("script block_count=" ^ Int.to_string (Nod_vec.length blocks));
  let label_by_block = Block.Table.create () in
  Nod_vec.iteri blocks ~f:(fun idx block ->
    prerr_endline
      ("script label pass block " ^ Int.to_string idx ^ " " ^ Block.id_hum block);
    let base_label =
      if idx = 0
      then fn_label
      else "x"
    in
    let base_label = if idx = 0 then base_label else ensure_unique base_label in
    prerr_endline ("script add label " ^ base_label);
    Hashtbl.add_exn label_by_block ~key:block ~data:base_label);
  prerr_endline "script done"
;;
