open! Core
open! Nod_runtime_tests.Import

let program =
  {|
root(%fn_ptr:ptr, %x:i64) {
    alloca %slot:ptr, 8
    store %slot, %fn_ptr
    load %loaded:ptr, %slot
    call %loaded(%x) -> %res:i64
    ret %res
}
|}
;;

let harness =
  {|
#include <stdint.h>
#include <stdio.h>

static int64_t minus_five(int64_t x) { return x - 5; }

extern int64_t root(int64_t (*fn)(int64_t), int64_t value);

int main(void) {
  printf("%lld\n", (long long) root(minus_five, 99));
  return 0;
}
|}
;;

let run_case ~arch ~opt_flags ~label =
  let asm = Nod.compile_and_lower ~arch ~system:host_system ~opt_flags program in
  Out_channel.write_all ("/tmp/nod2_" ^ label ^ ".s") ~data:asm;
  let output = Nod.execute_asm ~arch ~system:host_system ~harness asm in
  printf "%s => %s\n" label output
;;

let () =
  run_case
    ~arch:`X86_64
    ~opt_flags:Nod.Eir.Opt_flags.no_opt
    ~label:"fp_stack_x86_no_opt";
  run_case
    ~arch:`X86_64
    ~opt_flags:Nod.Eir.Opt_flags.default
    ~label:"fp_stack_x86_opt";
  (match Lazy.force Nod.host_arch with
   | `Arm64 ->
     run_case
       ~arch:`Arm64
       ~opt_flags:Nod.Eir.Opt_flags.no_opt
       ~label:"fp_stack_arm64_no_opt";
     run_case
       ~arch:`Arm64
       ~opt_flags:Nod.Eir.Opt_flags.default
       ~label:"fp_stack_arm64_opt"
   | `X86_64 | `Other -> ())
;;
