open! Core
open! Nod

let run_case name program expected =
  let compiled = Dsl.compile_program_exn' program in
  let asm =
    compile_and_lower_functions
      ~arch:`X86_64
      ~system:(Lazy.force host_system)
      ~globals:compiled.Program.globals
      compiled.Program.functions
  in
  Out_channel.write_all ("/tmp/nod2_" ^ name ^ ".s") ~data:asm;
  printf "wrote /tmp/nod2_%s.s\n%!" name;
  let out =
    execute_asm ~arch:`X86_64 ~system:(Lazy.force host_system) ~harness:harness_source asm
  in
  printf "%s => %s (expected %s)\n%!" name out expected
;;

let () =
  run_case
    "heap_push_two"
    Nod_runtime_tests.Test_binary_heap.test_push_two_min_program
    "50";
  run_case "heap_pop" Nod_runtime_tests.Test_binary_heap.test_pop_program "10020";
  run_case
    "heap_push_pop_multiple"
    Nod_runtime_tests.Test_binary_heap.test_push_pop_multiple_program
    "103040"
;;
