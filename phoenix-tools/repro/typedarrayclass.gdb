set pagination off
set breakpoint pending on
break js::NativeGetProperty if $_any_caller_matches(".*js::Interpret", 4)
commands
  silent
  set $shape = *(void**)*obj.ptr
  set $base = *(void**)$shape
  set $clasp = *(void**)$base
  printf "clasp = %p\n", $clasp
  printf "begin = %p\n", &js::TypedArrayObject::anyClasses[0][0]
  printf "end   = %p\n", (char*)&js::TypedArrayObject::anyClasses + sizeof(js::TypedArrayObject::anyClasses)
  info symbol $clasp
  info symbol &js::TypedArrayObject::anyClasses[0][0]
  info symbol (char*)&js::TypedArrayObject::anyClasses + sizeof(js::TypedArrayObject::anyClasses)
  backtrace 3
  disable 1
  continue
end
run
