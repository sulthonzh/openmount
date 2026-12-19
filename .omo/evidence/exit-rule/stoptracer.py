# Evidence of branches test/evidence-exit-rule and test/evidence-dnc-macos-27; never merges.
#
# A session driver for the debugger (lldb). It runs a whole session and returns when the
# process has ended:
#
#   1. it launches the program, or it waits for a process by its name and attaches to it;
#   2. it lets the process run until the process has printed its STOP-TRACE-SYMBOL lines
#      (the addresses of the functions of interest as the process itself resolves them),
#      interrupts it, and sets a breakpoint at each of those addresses;
#   3. at every hit it prints the time, the thread, x0 and x1, and the stack;
#   4. at the end it prints how many hits there were.
#
# Why the addresses come from the process: in run 50414787439 the debugger's own lookup
# of CFRunLoopStop and _CFRunLoopStopMode gave locations that resolved, and none of them
# was hit, in four attempts, when the debugger launched the program and when it attached
# to it by name. A breakpoint at the address the process resolves is the one on the path
# that is executed.
#
# The session runs on the thread of the debugger's command interpreter; the communication
# with the debug server has its own thread, so the process is followed by polling its
# state. A breakpoint has no command of its own, so a hit stops the process; the loop sees
# the stop, prints, and continues. After every continue the loop waits until the process
# has left the stopped state, so that a stop which follows at once is seen as a new one.
#
# The configuration is a file of key=value lines named by the environment variable
# STOPTRACER_CONFIG:
#   symbol_log=<file>     where the process writes its STOP-TRACE-SYMBOL lines
#   first_wait=<seconds>  how long the process runs before it is first interrupted
#   retry=<seconds>       how long it runs between two attempts
#   max_wait=<seconds>    after this the breakpoints go to what there is
#   exe=<file>            with argv: the debugger launches the program
#   argv=["<arg>", ...]   the arguments of the launched program
#   stdout_path=<file>    the standard output of the launched program
#   attach_name=<name>    wait for a process with this name and attach to it
#   by_name=yes           also set every breakpoint the way the debugger looks it up
import json
import lldb
import os
import re
import sys
import time
import traceback

# (function, kind of hit)
SYMBOLS = [
    ("CFRunLoopStop", "stop"),
    ("_CFRunLoopStopMode", "stop"),
    ("CFRunLoopStopInMode", "stop"),
    ("CFRunLoopRunSpecific", "run"),
    ("exit", "exit"),
]
FRAMES = {"stop": 44, "run": 18, "exit": 16}
LIMIT = {"stop": 500, "run": 300, "exit": 8}
FULL_RUN_HITS = 200
LINE = re.compile(r"STOP-TRACE-SYMBOL (\w+)=(0x[0-9a-fA-F]+|NOT-FOUND)")
END_STATES = (lldb.eStateExited, lldb.eStateDetached, lldb.eStateInvalid)
STOP_STATES = (lldb.eStateStopped, lldb.eStateCrashed, lldb.eStateSuspended)

S = {}


def log(text):
    sys.stdout.write(text + "\n")
    sys.stdout.flush()


def shown(address):
    return "no address" if address is None else "0x%x" % address


def load_config(path):
    config = {}
    for raw in open(path):
        raw = raw.strip()
        if not raw or "=" not in raw:
            continue
        key, value = raw.split("=", 1)
        if value.startswith("["):
            value = json.loads(value)
        config[key.strip()] = value
    for key in ("first_wait", "retry", "max_wait"):
        config[key] = float(config.get(key, 3.0))
    return config


def read_symbols(path):
    """The addresses the process reported, by name; empty when nothing is there yet."""
    try:
        text = open(path, errors="replace").read()
    except OSError:
        return {}
    found = {}
    for match in LINE.finditer(text):
        found[match.group(1)] = None if match.group(2) == "NOT-FOUND" else int(match.group(2), 16)
    return found


def lookup(target, name):
    """The address the debugger's own lookup gives for a function."""
    found = target.FindSymbols(name, lldb.eSymbolTypeCode)
    if found.GetSize() < 1:
        return None
    symbol = found.GetContextAtIndex(0).GetSymbol()
    if not symbol.IsValid():
        return None
    return symbol.GetStartAddress().GetLoadAddress(target)


def register(frame, name):
    value = frame.FindRegister(name)
    if value.IsValid():
        return value.GetValueAsUnsigned()
    return 0


def stack(thread, count, prefix="      "):
    target = S["target"]
    lines = []
    total = thread.GetNumFrames()
    for index in range(min(count, total)):
        frame = thread.GetFrameAtIndex(index)
        module = frame.GetModule().GetFileSpec().GetFilename() or "?"
        lines.append("%sframe %d: %s 0x%x %s" % (
            prefix, index, module, frame.GetPCAddress().GetLoadAddress(target),
            frame.GetFunctionName() or "?"))
    if total > count:
        lines.append(prefix + "... %d frames in all" % total)
    return lines


def is_main(thread):
    return thread.GetQueueName() == "com.apple.main-thread" or thread.GetIndexID() == 1


def main_thread(process):
    for index in range(process.GetNumThreads()):
        thread = process.GetThreadAtIndex(index)
        if is_main(thread):
            return thread
    return None


def report(process, thread, kind, label):
    number = S["hits"].get(kind, 0) + 1
    S["hits"][kind] = number
    target = S["target"]
    top = thread.GetFrameAtIndex(0)
    log("TRACE %s number %d epoch %.3f | thread %d index %d queue %s | pc 0x%x x0 0x%x x1 0x%x | %s" % (
        kind.upper(), number, time.time(), thread.GetThreadID(), thread.GetIndexID(),
        thread.GetQueueName() or "?", top.GetPCAddress().GetLoadAddress(target),
        register(top, "x0"), register(top, "x1"), label))
    if kind != "run" or number <= FULL_RUN_HITS:
        for line in stack(thread, FRAMES[kind]):
            log(line)
    if kind == "stop" and not is_main(thread):
        other = main_thread(process)
        if other is not None and other.GetIndexID() != thread.GetIndexID():
            log("      the main thread at that moment:")
            for line in stack(other, 14):
                log(line)
    if number == LIMIT[kind]:
        for breakpoint in S["breakpoints"].get(kind, []):
            breakpoint.SetEnabled(False)
        log("TRACE the limit of %d hits of kind %s is reached; its breakpoints are off" % (number, kind))


def add_breakpoint(breakpoint, name, kind, label):
    """Keeps a breakpoint with the address at which it will be seen."""
    if breakpoint is None or not breakpoint.IsValid() or breakpoint.GetNumLocations() < 1:
        log("TRACE no breakpoint was made for %s (%s)" % (name, label))
        return
    address = breakpoint.GetLocationAtIndex(0).GetAddress().GetLoadAddress(S["target"])
    error = lldb.SBError()
    data = S["process"].ReadMemory(address, 8, error)
    text = data.hex() if error.Success() else "not read: " + (error.GetCString() or "?")
    log("TRACE breakpoint for %s at 0x%x (%s): %d location(s), %d resolved; the first 8 bytes there: %s" % (
        name, address, label, breakpoint.GetNumLocations(), breakpoint.GetNumResolvedLocations(), text))
    S["breakpoints"].setdefault(kind, []).append(breakpoint)
    S["at"][address] = (kind, "%s (%s)" % (name, label))


def arm(symbols, config):
    target = S["target"]
    for name, kind in SYMBOLS:
        mine = symbols.get(name)
        theirs = lookup(target, name)
        log("TRACE symbol %s: the process says %s; the debugger's lookup says %s" % (name, shown(mine), shown(theirs)))
        if mine:
            add_breakpoint(target.BreakpointCreateByAddress(mine), name, kind, "the address the process reported")
        elif theirs:
            add_breakpoint(target.BreakpointCreateByAddress(theirs), name, kind, "the debugger's lookup; the process gave no address")
        if config.get("by_name") == "yes" and theirs:
            add_breakpoint(target.BreakpointCreateByName(name), name, kind, "set by name")
    S["breakpoints"].setdefault("stop", [])
    log("TRACE armed at epoch %.3f with %d breakpoints" % (time.time(), sum(len(v) for v in S["breakpoints"].values())))


def handle_stop(process, config, state):
    """Called while the process is stopped."""
    hits = []
    for index in range(process.GetNumThreads()):
        thread = process.GetThreadAtIndex(index)
        if thread.GetStopReason() == lldb.eStopReasonBreakpoint:
            hits.append(thread)
    if hits:
        for thread in hits:
            top = thread.GetFrameAtIndex(0)
            pc = top.GetPCAddress().GetLoadAddress(S["target"])
            kind, label = S["at"].get(pc, ("stop", "a breakpoint that is not in the table, 0x%x" % pc))
            report(process, thread, kind, label)
        return
    if state["armed"]:
        reasons = []
        for index in range(process.GetNumThreads()):
            thread = process.GetThreadAtIndex(index)
            if thread.GetStopReason() != lldb.eStopReasonNone:
                reasons.append("thread %d: reason %d" % (thread.GetIndexID(), thread.GetStopReason()))
        log("TRACE the process stopped for another reason at epoch %.3f: %s" % (time.time(), ", ".join(reasons) or "none given"))
        return
    symbols = read_symbols(config["symbol_log"])
    if all(name in symbols for name, _ in SYMBOLS):
        arm(symbols, config)
        state["armed"] = True
    else:
        log("TRACE interrupted at epoch %.3f, but %d of %d symbol lines are there" % (
            time.time(), len(symbols), len(SYMBOLS)))


def run_command(debugger, command):
    interpreter = debugger.GetCommandInterpreter()
    result = lldb.SBCommandReturnObject()
    interpreter.HandleCommand(command, result)
    if not result.Succeeded():
        log("TRACE the command '%s' did not succeed: %s%s" % (
            command, (result.GetOutput() or "")[-300:], (result.GetError() or "")[-300:]))
        return False
    return True


def continue_process(process, listener, event):
    process.Continue()
    deadline = time.time() + 3.0
    while process.GetState() in STOP_STATES and time.time() < deadline:
        listener.WaitForEvent(0.01, event)


def session():
    path = os.environ.get("STOPTRACER_CONFIG")
    if not path:
        log("TRACE STOPTRACER_CONFIG is not set")
        return 1
    config = load_config(path)
    debugger = lldb.debugger
    S.clear()
    S.update({"target": None, "process": None, "breakpoints": {}, "at": {}, "hits": {}})
    debugger.SetAsync(True)
    started = time.time()
    target = debugger.GetSelectedTarget()
    if (target is None or not target.IsValid()) and config.get("exe"):
        run_command(debugger, 'target create "%s"' % config["exe"])
        target = debugger.GetSelectedTarget()
    if config.get("attach_name"):
        log("TRACE waiting for a process named %s (epoch %.3f)" % (config["attach_name"], time.time()))
        ok = run_command(debugger, "process attach --name %s --waitfor" % config["attach_name"])
        target = debugger.GetSelectedTarget()
    else:
        arguments = " ".join('"%s"' % one for one in config.get("argv", []))
        command = "process launch"
        if config.get("stdout_path"):
            command += ' --stdout "%s"' % config["stdout_path"]
        ok = run_command(debugger, "%s -- %s" % (command, arguments))
    if target is None or not target.IsValid():
        log("TRACE no target: nothing to run or attach to")
        return 1
    S["target"] = target
    process = target.GetProcess()
    if not ok or process is None or not process.IsValid():
        log("TRACE no process: the launch or the attach did not give one")
        return 1
    S["process"] = process
    log("TRACE the session has pid %d (%s) at epoch %.3f" % (
        process.GetProcessID(), target.GetExecutable().GetFilename() or "?", time.time()))

    listener = debugger.GetListener()
    event = lldb.SBEvent()
    state = {"armed": False, "next": time.time() + config["first_wait"]}
    while True:
        status = process.GetState()
        if status in STOP_STATES:
            try:
                handle_stop(process, config, state)
            except Exception:
                log("TRACE error while the process was stopped:\n" + traceback.format_exc())
            continue_process(process, listener, event)
        elif status in END_STATES:
            log("TRACE the process ended at epoch %.3f (%s, status %s) after %.2f s; hits: %s" % (
                time.time(), lldb.SBDebugger.StateAsString(status), process.GetExitStatus(),
                time.time() - started, sorted(S["hits"].items())))
            return 0
        elif not state["armed"] and time.time() >= state["next"]:
            if time.time() - started >= config["max_wait"]:
                symbols = read_symbols(config["symbol_log"])
                log("TRACE %d symbol lines of %d after %.1f s; arming with what is there" % (
                    len(symbols), len(SYMBOLS), time.time() - started))
                arm(symbols, config)
                state["armed"] = True
            else:
                log("TRACE interrupting the process at epoch %.3f to read its symbol lines" % time.time())
                process.SendAsyncInterrupt()
                state["next"] = time.time() + config["retry"]
        listener.WaitForEvent(0.02, event)


def __lldb_init_module(debugger, internal_dict):
    log("TRACE stoptracer loaded")
