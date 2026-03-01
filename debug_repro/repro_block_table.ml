open! Core

module Block = Nod_core.Block
module Fn_state = Nod_core.Fn_state
module Ir = Nod_core.Ir

let mk id dfs =
  let fn_state = Fn_state.create () in
  let b =
    Block.create
      ~id_hum:id
      ~terminal:(Fn_state.alloc_instr fn_state ~ir:Ir.unreachable)
  in
  Block.set_dfs_id b (Some dfs);
  b
;;

let () =
  let b0 = mk "b0" 0 in
  let b1 = mk "b1" 1 in
  let t = Block.Table.create () in
  Hashtbl.add_exn t ~key:b0 ~data:0;
  print_endline "added b0";
  Hashtbl.add_exn t ~key:b1 ~data:1;
  print_endline "added b1";
  Printf.printf "len=%d\n" (Hashtbl.length t)
;;
