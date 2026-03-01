open! Core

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

let () =
  let id = "%root" in
  let raw = sprintf "%s__%s" "root" id in
  prerr_endline ("raw=" ^ raw);
  let s = sanitize_identifier raw in
  prerr_endline ("san=" ^ s)
;;
