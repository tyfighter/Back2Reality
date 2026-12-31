"""
fix_gcc_stddef.py FILE... - make gcc 1.35's private stddef.h (SPEC 001.gcc1.35 / 085.gcc) declare
size_t only when the system headers haven't: IRIX 5.3's stdio.h declares it (unsigned int)
under the guard _SIZE_T / _SIZE_T_, and cfe rejects the second, different typedef.
"""
import sys
OLD = 'typedef unsigned long size_t;\n'
NEW = ('#if !defined(_SIZE_T) && !defined(_SIZE_T_)   /* (IRIX: stdio.h may have it already) */\n'
       '#define _SIZE_T\n'
       'typedef unsigned int size_t;\n'
       '#endif\n')
for p in sys.argv[1:]:
    s = open(p, encoding='latin-1', newline='').read()
    if OLD in s:
        open(p, 'w', encoding='latin-1', newline='').write(s.replace(OLD, NEW))
        print('fixed', p)
    else:
        print('unchanged', p)
