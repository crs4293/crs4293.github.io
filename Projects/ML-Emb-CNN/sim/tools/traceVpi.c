#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vpi_user.h>

static FILE *out;
static const char *filter;

static int wanted(const char *name)
{
    if (!filter || !*filter) {
        return 1;
    }
    const char *p = filter;
    while (*p) {
        const char *comma = strchr(p, ',');
        size_t len = comma ? (size_t)(comma - p) : strlen(p);
        const char *tail = name + strlen(name);
        if (strlen(name) >= len && strncmp(tail - len, p, len) == 0) {
            return 1;
        }
        if (!comma) {
            break;
        }
        p = comma + 1;
    }
    return 0;
}

static PLI_INT32 changed(p_cb_data d)
{
    s_vpi_value v;
    v.format = vpiBinStrVal;
    vpi_get_value(d->obj, &v);
    fprintf(out, "%llu %s %s\n",
            ((unsigned long long)d->time->high << 32) | d->time->low,
            vpi_get_str(vpiFullName, d->obj), v.value.str);
    return 0;
}

static void watch(vpiHandle scope)
{
    vpiHandle it, h;
    it = vpi_iterate(vpiNet, scope);
    if (it) {
        while ((h = vpi_scan(it))) {
            if (!wanted(vpi_get_str(vpiFullName, h))) {
                continue;
            }
            static s_vpi_time t = { vpiSimTime, 0, 0, 0 };
            static s_vpi_value v = { vpiBinStrVal };
            s_cb_data cb = { 0 };
            cb.reason = cbValueChange;
            cb.cb_rtn = changed;
            cb.obj = h;
            cb.time = &t;
            cb.value = &v;
            vpi_register_cb(&cb);
            s_vpi_value now;
            now.format = vpiBinStrVal;
            vpi_get_value(h, &now);
            fprintf(out, "0 %s %s\n", vpi_get_str(vpiFullName, h), now.value.str);
        }
    }
    it = vpi_iterate(vpiInternalScope, scope);
    if (it) {
        while ((h = vpi_scan(it))) {
            watch(h);
        }
    }
}

static PLI_INT32 begin(p_cb_data d)
{
    const char *name = getenv("TRACE_FILE");
    out = fopen(name ? name : "trace.txt", "w");
    filter = getenv("TRACE_SIGNALS");
    vpiHandle it = vpi_iterate(vpiModule, NULL), h;
    while ((h = vpi_scan(it))) {
        watch(h);
    }
    return 0;
}

static PLI_INT32 end(p_cb_data d)
{
    fclose(out);
    return 0;
}

static void startup(void)
{
    s_cb_data cb = { 0 };
    cb.reason = cbStartOfSimulation;
    cb.cb_rtn = begin;
    vpi_register_cb(&cb);
    cb.reason = cbEndOfSimulation;
    cb.cb_rtn = end;
    vpi_register_cb(&cb);
}

void (*vlog_startup_routines[])(void) = { startup, 0 };
