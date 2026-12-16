"""Optional machine-wide GPU counter for the macOS QA runner only."""
import ctypes as c
import functools


def _function(lib, name, result, *args):
    f = getattr(lib, name)
    f.restype, f.argtypes = result, args
    return f


def _reader():
    # IOReport is private and its units vary. Don't infer watts from GPU
    # utilization, or treat an absent counter as a device drawing no power.
    io = c.CDLL("/usr/lib/libIOReport.dylib")
    cf = c.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
    ptr, index = c.c_void_p, c.c_long
    make = _function(cf, "CFStringCreateWithCString", ptr, ptr, c.c_char_p, c.c_uint32)
    release = _function(cf, "CFRelease", None, ptr)
    equal = _function(cf, "CFEqual", c.c_bool, ptr, ptr)
    lookup = _function(cf, "CFDictionaryGetValue", ptr, ptr, ptr)
    count = _function(cf, "CFArrayGetCount", index, ptr)
    item = _function(cf, "CFArrayGetValueAtIndex", ptr, ptr, index)
    group = _function(io, "IOReportCopyChannelsInGroup", ptr, ptr, ptr, index, index, index)
    subscribe = _function(io, "IOReportCreateSubscription", ptr, ptr, ptr, c.POINTER(ptr), index, ptr)
    sample = _function(io, "IOReportCreateSamples", ptr, ptr, ptr, ptr)
    name = _function(io, "IOReportChannelGetChannelName", ptr, ptr)
    unit = _function(io, "IOReportChannelGetUnitLabel", ptr, ptr)
    value = _function(io, "IOReportSimpleGetIntegerValue", c.c_int64, ptr, index)

    # One subscription and constant keys for the lifetime of the CLI.
    model, key, target, nj = [make(None, s, 0x08000100) for s in
                              (b"Energy Model", b"IOReportChannels", b"GPU Energy", b"nJ")]
    channels = group(model, None, 0, 0, 0)
    subscribed = ptr()
    handle = channels and subscribe(None, channels, c.byref(subscribed), 0, None)
    if not handle:
        return lambda: None

    def read():
        snapshot = sample(handle, channels, None)
        if not snapshot:
            return None
        try:
            rows = lookup(snapshot, key)
            for i in range(count(rows) if rows else 0):
                row = item(rows, i)
                label = name(row)
                if label and equal(label, target):
                    units = unit(row)
                    if units and equal(units, nj):
                        counter = value(row, 0)
                        return counter * 1e-9 if counter >= 0 else None
            return None
        finally:
            release(snapshot)

    return read


@functools.lru_cache(maxsize=1)
def gpu_counter():
    try:
        return _reader()
    except (AttributeError, OSError):
        return lambda: None


def average_watts(phase):
    values = [row[5] for row in phase]
    if None in values or any(a > b for a, b in zip(values, values[1:])):
        return None
    return round((values[-1] - values[0]) / (phase[-1][0] - phase[0][0]), 3)
