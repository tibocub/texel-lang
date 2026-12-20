import ctypes, sys
lib = ctypes.CDLL(sys.argv[1])
lib.dot.restype = ctypes.c_double
a = (ctypes.c_double * 3)(1, 2, 3); b = (ctypes.c_double * 3)(4, 5, 6)
assert lib.dot(a, b, 3) == 32.0
lib.accumulator_new.restype = ctypes.c_void_p
lib.accumulator_total.restype = ctypes.c_double
lib.accumulator_total.argtypes = [ctypes.c_void_p]
lib.accumulator_add.argtypes = [ctypes.c_void_p, ctypes.c_double]
lib.accumulator_release.argtypes = [ctypes.c_void_p]
acc = lib.accumulator_new()
lib.accumulator_add(acc, 1.5); lib.accumulator_add(acc, 2.0)
assert lib.accumulator_total(acc) == 3.5
lib.accumulator_release(acc)
print("python ok")
