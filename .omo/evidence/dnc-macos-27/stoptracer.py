# Evidence of branches test/evidence-exit-rule and test/evidence-dnc-macos-27; never merges.
#
# A session driver for the debugger (lldb). It runs a whole session and returns when the
# process has ended:
#
#   1. it launches the program, or it attaches to a running process by its pid;
#   2. it lets the process run until the process has printed its STOP-TRACE lines (the
#      addresses of the functions of interest as the process itself resolves them, and the
#      address of its main run loop); if the process is running, it interrupts it; then it
#      sets a breakpoint at each address;
#   3. at every hit it prints the time, the thread, x0 and x1, whether x0 names the main run
#      loop, and the stack;
#   4. at the end it prints how many hits there were.
#
# Why the addresses come from the process: in run 50414787439 the debugger's own lookup of
# CFRunLoopStop and _CFRunLoopStopMode gave locations that resolved, and none of them was
# hit, in four attempts; those breakpoints were set before the process existed. Set after
# the process exists, the lookup agreed with the process on both images (run 50418255850).
# The address the process resolves is right in both cases.
#
# The session runs on the thread of the debugger's command interpreter; the communication
# with the debug server has its own thread, so the process is followed by polling its
# state. A breakpoint has no command of its own, so a hit stops the process; the loop sees
# the stop, prints, and continues. After every continue the loop waits until the process
# has left the stopped state, so that a stop which follows at once is seen as a new one.
# WaitForEvent of the debugger takes a whole number of seconds: every wait in here is 0,
# and the pauses are sleeps.
#
# The configuration is a file of key=value lines named by the environment variable
# STOPTRACER_CONFIG:
#   symbol_log=<file>        where the process writes its STOP-TRACE lines
#   first_wait=<seconds>     (a launched program) how long it runs before it is interrupted
#   retry=<seconds>          how long it runs between two attempts to read the lines
#   max_wait=<seconds>       after this the breakpoints go to what there is; with
#                            attach_pid_from_log it bounds the wait for the pid line
#   exe=<file>               with argv: the debugger launches the program
#   argv=["<arg>", ...]      the arguments of the launched program
#   stdout_path=<file>       the standard output of the launched program
#   attach_pid=<number>      attach to this process at once
#   attach_pid_from_log=yes  wait for STOP-TRACE-PID=<number> in the symbol log, then attach
#   attach_name=<name>       wait for a process with this name (slow: measured 5.4 s)
#   main_loop_only=yes       only a stop or a run of the main run loop stops the process;
#                            the other hits satisfy no condition and are continued by the
#                            debugger itself. The breakpoint of kind run is then also scoped
#                            to the main thread: only that thread can run the main run loop,
#                            and a run loop of any other thread would cost a stop for
#                            nothing. The breakpoints of kind stop stay on every thread: a
#                            stop of the main run loop can be sent from any thread (run
#                            50424051726: the hit came from the detached task).
#   by_name=yes              also set every breakpoint the way the debugger looks it up
# The thread of the drain (round 11). The thread whose return from the base run loop ends the
# process is found by its stack (it names swift_task_asyncMainDrainQueue), never by its queue
# label: in round 10 the label com.apple.main-thread was carried by six or seven threads of
# one process, and the thread the tracer took for the main thread never hit a breakpoint. At
# every stop the tracer prints the stack of the thread of the drain and lists the other
# threads that are inside a run loop at that moment.
# The block that ends a run (round 12). In both samples of round 11 that ended without a result
# the last stop was on the thread that runs main (index 1), with no nested loop above the base
# loop: a block of the base loop called CFRunLoopStop. The block has no frame of its own, so at
# a stop on index 1 the tracer reads it from the callee-saved registers of the frame that calls
# it out and prints the image and the symbol of its code, and lists every other thread that is
# inside a run loop at that moment, idle ones included. Nothing is added to the other stops.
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
KINDS = ("stop", "run", "exit", "other")
FRAMES = {"stop": 120, "run": 24, "exit": 16, "other": 12}
LIMIT = {"stop": 400, "run": 400, "exit": 8, "other": 12}
FULL_RUN_HITS = 120
LINE = re.compile(r"STOP-TRACE-SYMBOL (\w+)=(0x[0-9a-fA-F]+|NOT-FOUND)")
MAIN = re.compile(r"STOP-TRACE-MAINLOOP=(0x[0-9a-fA-F]+)")
PID = re.compile(r"STOP-TRACE-PID=(\d+)")
END_STATES = (lldb.eStateExited, lldb.eStateDetached, lldb.eStateInvalid)
STOP_STATES = (lldb.eStateStopped, lldb.eStateCrashed, lldb.eStateSuspended)
STATE_NAMES = {
    lldb.eStateInvalid: "invalid", lldb.eStateUnloaded: "unloaded", lldb.eStateConnected: "connected",
    lldb.eStateAttaching: "attaching", lldb.eStateLaunching: "launching", lldb.eStateStopped: "stopped",
    lldb.eStateRunning: "running", lldb.eStateStepping: "stepping", lldb.eStateCrashed: "crashed",
    lldb.eStateDetached: "detached", lldb.eStateExited: "exited", lldb.eStateSuspended: "suspended",
}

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
    """The addresses the process reported, by name, and the address of its main run loop."""
    try:
        text = open(path, errors="replace").read()
    except OSError:
        return {}, None
    found = {}
    for match in LINE.finditer(text):
        found[match.group(1)] = None if match.group(2) == "NOT-FOUND" else int(match.group(2), 16)
    loop = MAIN.search(text)
    return found, (int(loop.group(1), 16) if loop else None)


def pid_in_log(path):
    try:
        text = open(path, errors="replace").read()
    except OSError:
        return None
    match = PID.search(text)
    return match.group(1) if match else None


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


DRAIN = "asyncMainDrain"
LOOP = "__CFRunLoopRun"
# Frames at the top of a thread that waits for work of its own: such a thread is not inside a
# run loop, so its stack is not unwound further.
IDLE = ("__workq_kernreturn", "__semwait_signal", "kevent", "__select", "__psynch_cvwait", "__ulock_wait",
        "__psynch_mutexwait", "sigsuspend", "semaphore_wait_trap", "__wait4", "__recvfrom", "__accept",
        "__psynch_rw_rdlock", "__psynch_rw_wrlock")


def names(thread, count, first=0):
    """The names of a thread's frames from frame first on, at most count of them. Only the
    frames asked for are unwound."""
    out = []
    index = first
    while len(out) < count:
        frame = thread.GetFrameAtIndex(index)
        if not frame.IsValid():
            break
        out.append(frame.GetFunctionName() or "?")
        index += 1
    return out


def base_thread(process):
    """The thread that runs the drain of the async main: the thread whose stack names
    swift_task_asyncMainDrainQueue. Its return from the base run loop ends the process. A
    queue label does not identify it (round 10: in each of 40 samples six or seven threads
    sent stops of the main run loop, the label com.apple.main-thread was read on most of
    them, and it was empty on one read of a thread that carried it on the next), so its stack
    does. Returns the thread and the depth of the frame that names the drain, or (None, -1).
    The stacks are searched in three widths, since frames that are unwound once stay unwound."""
    for width in (24, 96, 4000):
        for index in range(process.GetNumThreads()):
            thread = process.GetThreadAtIndex(index)
            if not thread.IsValid():
                continue
            for depth, name in enumerate(names(thread, width)):
                if DRAIN in name:
                    return thread, depth
    # Round 11: under the debugger no frame of the base thread named the drain in 40 samples,
    # because the unwinder stops at the async hop under CFMainExecutor.run(); the same frames
    # were named at the exit hit, below the hop. The thread that runs main is the first thread
    # of the process: index 1 in both samples of round 11 that ended without a result.
    for index in range(process.GetNumThreads()):
        thread = process.GetThreadAtIndex(index)
        if thread.IsValid() and thread.GetIndexID() == 1:
            return thread, -1
    return None, -1


def loop_threads(process, hitting, limit=8, skip_idle=True):
    """A count, then one line for each other thread that is inside a run loop at this moment:
    its index, its queue label, and what runs that loop (the frames under __CFRunLoopRun).
    Several threads can be inside the main run loop at once (round 10). A thread that waits
    for work of its own is left out, unless skip_idle is false: in round 11 the base thread
    itself waited between two blocks at nearly every stop, and was left out with them."""
    lines = []
    inside = 0
    for index in range(process.GetNumThreads()):
        thread = process.GetThreadAtIndex(index)
        if not thread.IsValid() or thread.GetThreadID() == hitting.GetThreadID():
            continue
        top = names(thread, 2)
        if not top or (skip_idle and any(mark in name for name in top for mark in IDLE)):
            continue
        frames = names(thread, 60)
        for depth, name in enumerate(frames):
            if LOOP in name:
                inside += 1
                if len(lines) < limit:
                    below = frames[depth + 1:depth + 6]
                    lines.append("      thread %d index %d queue %s is inside a run loop (frame %d), run by: %s" % (
                        thread.GetThreadID(), thread.GetIndexID(), thread.GetQueueName() or "?", depth,
                        " <- ".join(part[:64] for part in below) or "the bottom of its stack"))
                break
    lines.insert(0, "      other threads inside a run loop at that moment: %d" % inside)
    return lines


def block_of(process, thread):
    """The block that the base run loop is calling out. A block is a pointer whose first word is
    its class (a symbol with NSConcrete in its name) and whose third word is its code. The block
    that ends a run tail-calls CFRunLoopStop and has no frame of its own, so its code is read from
    the callee-saved registers of the frame that calls it out (frame 1, under
    __CFRUNLOOP_IS_CALLING_OUT_TO_A_BLOCK__). The image and the symbol of that code name the
    code that made the block."""
    lines = []
    if thread.GetNumFrames() < 2 or "BLOCK" not in (thread.GetFrameAtIndex(1).GetFunctionName() or ""):
        return lines
    frame = thread.GetFrameAtIndex(1)
    target = S["target"]
    seen = set()
    for name in ("x19", "x20", "x21", "x22", "x23", "x24", "x25", "x26", "x27", "x28"):
        value = register(frame, name)
        if value < 0x1000 or value in seen:
            continue
        seen.add(value)
        error = lldb.SBError()
        cls = process.ReadUnsignedFromMemory(value, 8, error)
        code = process.ReadUnsignedFromMemory(value + 16, 8, error) if error.Success() else 0
        if not error.Success() or not code:
            continue
        kind = target.ResolveLoadAddress(cls).GetSymbol().GetName() or "?"
        if "NSConcrete" not in kind:
            continue
        where = target.ResolveLoadAddress(code)
        module = where.GetModule().GetFileSpec().GetFilename() or "?"
        symbol = where.GetSymbol()
        start = symbol.GetStartAddress().GetLoadAddress(target)
        lines.append("      register %s of frame 1 holds a block at 0x%x (%s); its code is 0x%x, in %s: %s+0x%x" % (
            name, value, kind, code, module, symbol.GetName() or "?", code - start if start else 0))
    if not lines:
        lines.append("      no callee-saved register of frame 1 holds a block")
    return lines


def report(process, thread, kind, label):
    number = S["hits"].get(kind, 0) + 1
    S["hits"][kind] = number
    target = S["target"]
    top = thread.GetFrameAtIndex(0)
    x0 = register(top, "x0")
    if kind in ("stop", "run") and S.get("main_loop"):
        loop = S["main_loop"]
        label += "; x0 %s" % ("names the main run loop" if x0 == loop else "names a run loop other than the main run loop")
    log("TRACE %s number %d epoch %.3f | thread %d index %d queue %s | pc 0x%x x0 0x%x x1 0x%x | %s" % (
        kind.upper(), number, time.time(), thread.GetThreadID(), thread.GetIndexID(),
        thread.GetQueueName() or "?", top.GetPCAddress().GetLoadAddress(target), x0,
        register(top, "x1"), label))
    if kind != "run" or number <= FULL_RUN_HITS:
        for line in stack(thread, FRAMES[kind]):
            log(line)
    if kind == "stop":
        # A stop on the thread that runs main is the one that can end the run (round 11: the
        # last stop of both lost samples, and no stop of any other sample).
        on_base = thread.GetIndexID() == 1
        if on_base:
            log("      the stop is on the thread that runs main: the block being called out")
            try:
                lines = block_of(process, thread)
            except Exception:
                lines = ["      the block could not be read:" + traceback.format_exc()]
            for line in lines:
                log(line)
        base = process.GetThreadByID(S["base_tid"]) if S.get("base_tid") else main_thread(process)
        if base is not None and base.IsValid() and base.GetThreadID() != thread.GetThreadID():
            log("      the thread of the drain at that moment:")
            for line in stack(base, 30):
                log(line)
        for line in loop_threads(process, thread, limit=40 if on_base else 8, skip_idle=not on_base):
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
    S["at"].setdefault(address, (kind, "%s (%s)" % (name, label)))


def arm(symbols, main_loop, config):
    target = S["target"]
    S["main_loop"] = main_loop
    only = config.get("main_loop_only") == "yes" and main_loop is not None
    for name, kind in SYMBOLS:
        mine = symbols.get(name)
        theirs = lookup(target, name)
        log("TRACE symbol %s: the process says %s; the debugger's lookup says %s" % (name, shown(mine), shown(theirs)))
        address = mine if mine else theirs
        if address:
            breakpoint = target.BreakpointCreateByAddress(address)
            if only and kind in ("stop", "run"):
                breakpoint.SetCondition("$x0 == 0x%x" % main_loop)
            add_breakpoint(breakpoint, name, kind, "the address the process reported" if mine
                           else "the debugger's lookup; the process gave no address")
        if config.get("by_name") == "yes" and theirs:
            add_breakpoint(target.BreakpointCreateByName("^%s$" % name), name, kind, "set by name")
    if only:
        main, depth = base_thread(S["process"])
        how = "its stack names the drain of the async main at frame %d" % depth if main is not None else ""
        if main is None:
            main = main_thread(S["process"])
            how = "no stack names the drain of the async main; it is the first thread with the label of the main queue, or index 1"
        S["base_tid"] = main.GetThreadID() if main is not None else None
        if main is not None:
            log("TRACE the thread of the drain: thread %d index %d queue %s; %s; its top frames:" % (
                main.GetThreadID(), main.GetIndexID(), main.GetQueueName() or "?", how))
            for line in stack(main, 16):
                log(line)
        runs = S["breakpoints"].get("run", [])
        if main is not None and runs:
            tid = main.GetThreadID()
            scoped = 0
            for breakpoint in runs:
                try:
                    breakpoint.SetThreadID(tid)
                    scoped += 1
                except Exception:
                    log("TRACE a breakpoint of kind run could not be scoped to the main thread:\n" + traceback.format_exc())
            log("TRACE %d of %d breakpoint(s) of kind run are scoped to thread %d, the main thread (queue %s)" % (
                scoped, len(runs), tid, main.GetQueueName() or "?"))
        elif runs:
            log("TRACE the main thread was not found among the threads of the process; the breakpoint(s) of kind run are not scoped to it")
    S["breakpoints"].setdefault("stop", [])
    log("TRACE armed at epoch %.3f with %d breakpoints; the main run loop is %s; %s" % (
        time.time(), sum(len(one) for one in S["breakpoints"].values()), shown(main_loop),
        "only a stop or a run of the main run loop stops the process" if only
        else "every hit stops the process"))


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
            # On arm64 the debugger may name the instruction after the breakpoint.
            found = S["at"].get(pc) or S["at"].get(pc - 4)
            kind, label = found if found else ("other", "a breakpoint that is not in the table, at 0x%x" % pc)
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
    symbols, main_loop = read_symbols(config["symbol_log"])
    if all(name in symbols for name, _ in SYMBOLS) and main_loop:
        arm(symbols, main_loop, config)
        state["armed"] = True
    else:
        log("TRACE the process is stopped at epoch %.3f, and %d of %d symbol lines are there%s" % (
            time.time(), len(symbols), len(SYMBOLS), "" if main_loop else ", and the line with the main run loop is not"))


def run_command(debugger, command):
    interpreter = debugger.GetCommandInterpreter()
    result = lldb.SBCommandReturnObject()
    interpreter.HandleCommand(command, result)
    if not result.Succeeded():
        log("TRACE the command '%s' did not succeed: %s%s" % (
            command, (result.GetOutput() or "")[-300:], (result.GetError() or "")[-300:]))
        return False
    return True


def running(event):
    """Whether an event of the process says that the process is running."""
    return lldb.SBProcess.EventIsProcessEvent(event) and lldb.SBProcess.GetStateFromEvent(event) not in STOP_STATES


def pump(listener):
    """Takes every event that is waiting and lets go of it at once. The debugger brings the
    public state of a process up to date only when the event that carries it is released;
    an event kept in a variable leaves the state one event behind (measured, run
    50421941524)."""
    taken = 0
    event = lldb.SBEvent()
    while listener.WaitForEvent(0, event):
        taken += 1
    return taken


def continue_process(process, listener):
    """Continues the process and waits until it runs. The wait ends with the event that says
    so, not with the state of the process: when the next stop follows before the wait looks,
    the event of the running state and the event of the new stop are waiting together, the
    state says stopped again, and a wait on the state would run to its deadline (measured,
    run 50426107690 on macOS 27: three seconds between a stop hit and the exit hit that
    followed it, where the process was stopped at the exit the whole time)."""
    process.Continue()
    deadline = time.time() + 3.0
    while process.GetState() in STOP_STATES and time.time() < deadline:
        event = lldb.SBEvent()
        if listener.WaitForEvent(0, event) and running(event):
            return
        time.sleep(0.005)


def session():
    path = os.environ.get("STOPTRACER_CONFIG")
    if not path:
        log("TRACE STOPTRACER_CONFIG is not set")
        return 1
    config = load_config(path)
    debugger = lldb.debugger
    S.clear()
    S.update({"target": None, "process": None, "breakpoints": {}, "at": {}, "hits": {}, "main_loop": None, "base_tid": None})
    debugger.SetAsync(True)
    started = time.time()
    ok = True
    if config.get("attach_pid_from_log") == "yes":
        pid = None
        while pid is None:
            pid = pid_in_log(config["symbol_log"])
            if pid is None:
                if time.time() - started >= config["max_wait"]:
                    log("TRACE no pid line in %.1f s; nothing to attach to" % (time.time() - started))
                    return 1
                time.sleep(0.1)
        config["attach_pid"] = pid
        log("TRACE the process reports pid %s at epoch %.3f" % (pid, time.time()))
    if config.get("attach_pid"):
        began = time.time()
        ok = run_command(debugger, "process attach --pid %s" % config["attach_pid"])
        log("TRACE the attach command returned at epoch %.3f, after %.2f s" % (time.time(), time.time() - began))
    elif config.get("attach_name"):
        began = time.time()
        log("TRACE waiting for a process named %s (epoch %.3f)" % (config["attach_name"], began))
        ok = run_command(debugger, "process attach --name %s --waitfor" % config["attach_name"])
        log("TRACE the attach command returned at epoch %.3f, after %.2f s" % (time.time(), time.time() - began))
    else:
        target = debugger.GetSelectedTarget()
        if (target is None or not target.IsValid()) and config.get("exe"):
            run_command(debugger, 'target create "%s"' % config["exe"])
            target = debugger.GetSelectedTarget()
        arguments = " ".join('"%s"' % one for one in config.get("argv", []))
        command = "process launch"
        if config.get("stdout_path"):
            command += ' --stdout "%s"' % config["stdout_path"]
        ok = run_command(debugger, "%s -- %s" % (command, arguments))
    target = debugger.GetSelectedTarget()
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
    state = {"armed": False, "next": time.time() + config["first_wait"]}
    while True:
        status = process.GetState()
        if status in STOP_STATES:
            try:
                handle_stop(process, config, state)
            except Exception:
                log("TRACE error while the process was stopped:\n" + traceback.format_exc())
            continue_process(process, listener)
        elif status in END_STATES:
            log("TRACE the process ended at epoch %.3f (%s, status %s) after %.2f s; hits: %s" % (
                time.time(), STATE_NAMES.get(status, str(status)), process.GetExitStatus(),
                time.time() - started, sorted(S["hits"].items())))
            for kind in KINDS:
                for breakpoint in S["breakpoints"].get(kind, []):
                    log("TRACE the debugger counts %d hit(s) on a breakpoint of kind %s" % (breakpoint.GetHitCount(), kind))
            return 0
        elif not state["armed"] and time.time() >= state["next"]:
            if time.time() - started >= config["max_wait"]:
                symbols, main_loop = read_symbols(config["symbol_log"])
                log("TRACE %d symbol lines of %d after %.1f s; arming with what is there" % (
                    len(symbols), len(SYMBOLS), time.time() - started))
                arm(symbols, main_loop, config)
                state["armed"] = True
            else:
                log("TRACE interrupting the process at epoch %.3f to read its symbol lines" % time.time())
                process.SendAsyncInterrupt()
                state["next"] = time.time() + config["retry"]
        pump(listener)
        time.sleep(0.02)


def __lldb_init_module(debugger, internal_dict):
    log("TRACE stoptracer loaded")
