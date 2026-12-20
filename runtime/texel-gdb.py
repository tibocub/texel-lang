# gdb pretty-printers for what `texel emit-c` generates: str, array and counted class references.
# `texel debug FILE` loads this by itself; to use it elsewhere:  (gdb) source /path/to/texel-gdb.py
import gdb
import gdb.printing


class StrPrinter:
    def __init__(self, v):
        self.v = v

    def to_string(self):
        n = int(self.v['n'])
        if n == 0:
            return '""'
        return self.v['p'].string('utf-8', 'replace', min(n, 200)) + ('...' if n > 200 else '')

    def display_hint(self):
        return 'string'


class ArrayPrinter:
    def __init__(self, v):
        self.v = v

    def to_string(self):
        return 'array[%d]' % int(self.v['len'])

    def children(self):
        n = int(self.v['len'])
        data = self.v['data']
        for i in range(min(n, 100)):
            yield '[%d]' % i, data[i]

    def display_hint(self):
        return 'array'


class ArrayPtrPrinter:
    """An `array[T]` value is a pointer to its counted struct."""

    def __init__(self, v):
        self.v = v

    def to_string(self):
        if int(self.v) == 0:
            return 'NULL'
        return ArrayPrinter(self.v.dereference()).to_string()

    def children(self):
        if int(self.v) == 0:
            return iter(())
        return ArrayPrinter(self.v.dereference()).children()

    def display_hint(self):
        return 'array'


def lookup(v):
    t = v.type.strip_typedefs()
    if t.code == gdb.TYPE_CODE_STRUCT:
        name = t.tag or ''
        if name == 'tx_str' or str(v.type) == 'tx_str':
            return StrPrinter(v)
        if name.startswith('s_arr_'):
            return ArrayPrinter(v)
    if t.code == gdb.TYPE_CODE_PTR:
        target = t.target().strip_typedefs()
        if target.code == gdb.TYPE_CODE_STRUCT and (target.tag or '').startswith('s_arr_'):
            return ArrayPtrPrinter(v)
    return None


gdb.pretty_printers.append(lookup)
