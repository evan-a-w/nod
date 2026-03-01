open! Core
open! Nod

let () =
  let program = Nod_test.Test_nod_hashmap_program.hashmap_program in
  let compiled = Dsl.compile_program_exn' program in
  let asm =
    compile_and_lower_functions
      ~arch:`X86_64
      ~system:(Lazy.force host_system)
      ~globals:compiled.Program.globals
      compiled.Program.functions
  in
  Out_channel.write_all "/tmp/nod2_hashmap.s" ~data:asm;
  printf "wrote /tmp/nod2_hashmap.s\n%!";
  let output =
    execute_asm
      ~arch:`X86_64
      ~system:(Lazy.force host_system)
      asm
  in
  printf "program output: %s\n" output
;;
