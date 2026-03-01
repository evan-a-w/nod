open! Core
open! Import

type unprocessed_cfg =
  (Typed_var.t, string) Ir.t Nod_vec.t String.Map.t * string Nod_vec.t
[@@deriving sexp]

type output = (Typed_var.t, unprocessed_cfg) Program.t [@@deriving sexp]

val parse_string : string -> (output, Nod_error.t) result
