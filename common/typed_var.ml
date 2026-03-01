open! Core

type t =
  { name : string
  ; type_ : Type.t
  }
[@@deriving sexp, compare, equal, hash, fields]

let create ~name ~type_ = { name; type_ }

module T = struct
  type nonrec t = t

  let compare = [%compare: t]
  let hash = [%hash: t]
  let hash_fold_t = [%hash_fold: t]
  let t_of_sexp = t_of_sexp
  let sexp_of_t = sexp_of_t
end

include Comparable.Make (T)
include Hashable.Make (T)
