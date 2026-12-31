// Headless dump of an IDA database: full listing, names, function list.
// ARGV[1] = output path prefix.
#include <idc.idc>
static main()
{
    auto out, f, ea;
    out = ARGV[1];
    auto_wait();
    f = fopen(out + ".funcs.txt", "w");
    for (ea = get_next_func(0); ea != BADADDR; ea = get_next_func(ea))
        fprintf(f, "%08x %08x %s\n", ea, find_func_end(ea), get_func_name(ea));
    fclose(f);
    f = fopen(out + ".lst", "w");
    gen_file(OFILE_LST, f, get_inf_attr(INF_MIN_EA), get_inf_attr(INF_MAX_EA), 0);
    fclose(f);
    qexit(0);
}
