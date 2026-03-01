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
  let idx_by_block = Block.Table.create () in
  let blocks = Nod_vec.create () in
  let try_push block =
    let idx = Nod_vec.length blocks in
    match Hashtbl.add idx_by_block ~key:block ~data:idx with
    | `Duplicate -> ()
    | `Ok -> Nod_vec.push blocks block
  in
  Block.iter fn.root ~f:try_push;
  Stdio.printf "ok blocks=%d\n" (Nod_vec.length blocks)
;;
