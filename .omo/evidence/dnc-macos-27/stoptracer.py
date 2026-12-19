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
#                            debugger itself. The breakpoints of kind stop and of kind run
#                            stay on every thread: a stop of the main run loop can be sent
#                            from any thread (run 50424051726: the hit came from the detached
#                            task), and the main run loop is run on threads of the
#                            cooperative pool too (rounds 11 and 12). Until round 12 the
#                            breakpoints of kind run were scoped to a thread chosen at arm
#                            time, which was a thread of the pool in all 96 arm lines of
#                            rounds 11 and 12, so no run was recorded in two rounds.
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
#
# The stop judged by its stack, runs on every thread, the thread that runs main listed (round
# 13). Round 12 ran 60 samples and none ended without a result, so the reading above was not
# tried. It showed two faults of the tracer instead. First, index 1 is no identity of the thread
# that runs main: the debugger numbers the threads in the order it lists them when it attaches,
# and in all 96 arm lines of rounds 11 and 12 the thread taken for the drain was a thread of the
# cooperative pool, chosen by its queue label. Second, the runs of the main run loop were
# recorded nowhere, because their breakpoints were scoped to that thread. What the 950 stops of
# the two rounds say: all but two came from threads of the pool that carry the label of the main
# queue and run a run loop inside AppKit code or inside drainMainRunLoop() of the tests; the two
# others are the last stops of the dead samples, on the thread that runs main, 14 frames from
# CFRunLoopStop to start. From here a stop is judged by the stack of the thread that stops (it
# names the drain, the executor of the main actor, or CFRunLoopRun), then by the id of the
# thread (not one of the pool), then by index 1; at such a stop the block is read from the
# callee-saved registers and from the stack of frames 1 and 2, with its code and its words, and
# the registers of frame 0 that hold code and the instructions around the call are printed.
# Runs are recorded on every thread. At every stop and every run the threads outside the pool
# are listed with the top of their stacks, among them the thread that runs main.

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


POOL = 0xF00000000


def outside_pool(tid):
    """Whether a thread id is not one of the cooperative pool. In the 100 samples of rounds 11 and
    12 every thread of the pool carried the nibble F above its low 32 bits (0xF00000001,
    0xF00000a0a), and the thread that runs main and the two threads of AppKit had small ids. The
    nibble sits in the mask, which has nine hex digits: with eight the pool matched nothing, and
    the replay of the two rounds judged every stop (test_stoptracer.py)."""
    return (tid & POOL) != POOL


def base_marks(frame_names):
    """What a stack says for its thread being the one that runs main, or None: a frame that names
    the drain or the executor of the main actor (both were named in the two dead samples of
    round 11), else a frame named CFRunLoopRun, the run without a limit, which the drain runs."""
    for name in frame_names:
        if DRAIN in name or "CFMainExecutor.run" in name:
            return "a frame names the drain or the executor of the async main"
    for name in frame_names:
        if name == "CFRunLoopRun":
            return "a frame names CFRunLoopRun, the run without a limit"
    return None


def is_base_thread(frame_names, tid, index):
    """Whether a thread is taken for the one that runs main, and why. The stack decides first.
    The id and the index only add: a stop is read in full rather than missed."""
    mark = base_marks(frame_names)
    if mark:
        return True, mark
    if outside_pool(tid):
        return True, "its id is not one of the cooperative pool"
    if index == 1:
        return True, "index 1"
    return False, ""


def base_by_mark(process):
    """The thread that runs main among the threads outside the pool, by the marks of its stack.
    Returns the thread, or (None, -1) when no stack names the drain."""
    for index in range(process.GetNumThreads()):
        thread = process.GetThreadAtIndex(index)
        if thread.IsValid() and outside_pool(thread.GetThreadID()) and base_marks(names(thread, 24)):
            return thread, -1
    return None, -1


def outside_the_pool(process, limit=6, count=14):
    """A count, then the threads whose id is not one of the cooperative pool with the top of each
    stack: among them is the thread that runs main. In rounds 11 and 12 a run loop ran on
    threads of the pool at nearly every stop, and no line of a living sample said what the
    thread that runs main did at that moment."""
    lines = []
    found = 0
    for index in range(process.GetNumThreads()):
        thread = process.GetThreadAtIndex(index)
        if not thread.IsValid() or not outside_pool(thread.GetThreadID()):
            continue
        found += 1
        if len(lines) < limit:
            top = " <- ".join(part[:70] for part in names(thread, count))
            lines.append("      outside the pool: thread %d index %d queue %s: %s" % (
                thread.GetThreadID(), thread.GetIndexID(), thread.GetQueueName() or "?", top))
    lines.insert(0, "      threads outside the cooperative pool at that moment: %d" % found)
    return lines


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


CALLEE_SAVED = ("x19", "x20", "x21", "x22", "x23", "x24", "x25", "x26", "x27", "x28")
BLOCK_WORDS = 8


def code_at(address):
    """Where an address is code: the module and the symbol with its offset, or None."""
    target = S["target"]
    where = target.ResolveLoadAddress(address) if address else None
    if where is None or not where.IsValid():
        return None
    symbol = where.GetSymbol()
    if not symbol.IsValid() or symbol.GetType() != lldb.eSymbolTypeCode:
        return None
    start = symbol.GetStartAddress().GetLoadAddress(target)
    return "%s: %s+0x%x" % (where.GetModule().GetFileSpec().GetFilename() or "?",
                            symbol.GetName() or "?", address - start if start else 0)


def class_at(address):
    """The class of the object at an address, when its first word is a symbol of an Objective-C
    class. A packed isa is no pointer, and then there is no name."""
    error = lldb.SBError()
    isa = S["process"].ReadUnsignedFromMemory(address, 8, error)
    if not error.Success():
        return None
    symbol = S["target"].ResolveLoadAddress(isa & ~7).GetSymbol().GetName() or ""
    return symbol.split("_OBJC_CLASS_$_")[-1] if "_OBJC_CLASS_$_" in symbol else None


def read_block(process, address, label, loop):
    """A block at an address, or None when there is none. A block is a pointer whose first word is
    its class (a symbol with NSConcrete in its name), whose third word is its code and whose
    fifth word on is what it captured. Its words are printed as they are, each with what it
    names when that can be read."""
    error = lldb.SBError()
    cls = process.ReadUnsignedFromMemory(address, 8, error)
    if not error.Success():
        return None
    kind = S["target"].ResolveLoadAddress(cls).GetSymbol().GetName() or "?"
    if "NSConcrete" not in kind:
        return None
    lines = ["      %s: a block at 0x%x (%s)" % (label, address, kind)]
    for offset in range(8, 8 * BLOCK_WORDS, 8):
        value = process.ReadUnsignedFromMemory(address + offset, 8, error)
        if not error.Success():
            lines.append("      the word at +%d was not read: %s" % (offset, error.GetCString() or "?"))
            break
        if offset == 8:
            said = "the flags of the block"
        elif offset == 16:
            said = "the code of the block: " + (code_at(value) or "not in a module")
        elif value == loop:
            said = "the main run loop"
        elif code_at(value):
            said = "code in " + code_at(value)
        else:
            said = "an object of class " + class_at(value) if class_at(value) else ""
        lines.append("      +%d: 0x%x%s" % (offset, value, ", " + said if said else ""))
    return lines


def block_near(process, value, label, loop, offsets=(8, 16)):
    """The block at an address, else the blocks that the words at the offsets of it point to: a
    frame that walks the list of blocks of a run loop may keep an item of the list, and the
    block is its second word (the old layout) or its third word (the layout with a context)."""
    found = read_block(process, value, label, loop)
    if found:
        return found
    if value < 0x1000:
        return []
    error = lldb.SBError()
    lines = []
    for offset in offsets:
        pointed = process.ReadUnsignedFromMemory(value + offset, 8, error)
        if not error.Success():
            break
        found = read_block(process, pointed, "the word at +%d of what %s holds" % (offset, label), loop)
        if found:
            lines.extend(found)
    return lines


def blocks_in_registers(process, thread, depth, loop):
    """The blocks held in the callee-saved registers of a frame. The block has no frame of its own
    when it ends in a call to CFRunLoopStop, so it is looked for in what the frames that called
    it out kept in their registers."""
    lines = []
    frame = thread.GetFrameAtIndex(depth)
    if not frame.IsValid():
        return lines
    seen = set()
    for name in CALLEE_SAVED:
        value = register(frame, name)
        if value < 0x1000 or value in seen:
            continue
        seen.add(value)
        label = "register %s of frame %d" % (name, depth)
        try:
            lines.extend(block_near(process, value, label, loop))
        except Exception:
            lines.append("      %s: the block there could not be read:" % label + traceback.format_exc())
    return lines


def blocks_on_stack(process, thread, depth, loop, words=32):
    """The blocks that the stack of a frame holds: an item of the list of blocks that was spilled
    there is found by this when no register keeps it. The words from the stack pointer of the
    frame to the top of its frame are read, at most words of them."""
    lines = []
    frame = thread.GetFrameAtIndex(depth)
    if not frame.IsValid():
        return lines
    sp, top = frame.GetSP(), frame.GetCFA()
    if not sp or not top or top <= sp:
        return lines
    for address in range(sp, min(top, sp + 8 * words), 8):
        label = "the stack of frame %d at 0x%x" % (depth, address)
        try:
            value = process.ReadUnsignedFromMemory(address, 8, lldb.SBError())
            lines.extend(block_near(process, value, label, loop, (16, 8)))
        except Exception:
            lines.append("      %s: the block there could not be read:" % label + traceback.format_exc())
    return lines


def code_registers(thread):
    """The registers of frame 0 that hold code. The breakpoint is the first instruction of
    CFRunLoopStop, so the registers are those of the moment the block called it, and the caller
    had loaded the code of the block into one of them to call it."""
    lines = []
    top = thread.GetFrameAtIndex(0)
    for name in ("x8", "x9", "x10", "x16", "x17"):
        where = code_at(register(top, name))
        if where:
            lines.append("      register %s of frame 0 holds code in %s" % (name, where))
    return lines


def instructions(thread, depth, count, before=0):
    """The instructions of the function of a frame, from its start or from before where the frame
    is, with the instruction at the frame marked: they show which register kept the block and
    how the code of the block was called."""
    lines = []
    frame = thread.GetFrameAtIndex(depth)
    target = S["target"]
    pc = frame.GetPCAddress().GetLoadAddress(target)
    symbol = frame.GetSymbol()
    start = symbol.GetStartAddress().GetLoadAddress(target) if symbol.IsValid() else pc
    begin = start if not before else max(start, pc - 4 * before)
    listing = target.ReadInstructions(lldb.SBAddress(begin, target), count)
    for index in range(listing.GetSize()):
        inst = listing.GetInstructionAtIndex(index)
        address = inst.GetAddress().GetLoadAddress(target)
        lines.append("      %s0x%x: %s %s" % ("-> " if address == pc else "   ", address,
                                               inst.GetMnemonic(target), inst.GetOperands(target)))
    return lines


def words(process, address, count):
    """The first words of the run loop, as they are. A stop marks the data of the run that it
    ends, and the log keeps what that data could have been."""
    error = lldb.SBError()
    data = process.ReadMemory(address, 8 * count, error)
    if not error.Success():
        return ["      the words of the run loop at 0x%x were not read: %s" % (address, error.GetCString() or "?")]
    shown = ["+%d:0x%x" % (8 * index, int.from_bytes(data[8 * index:8 * index + 8], "little"))
             for index in range(count)]
    return ["      the run loop at 0x%x: %s" % (address, " ".join(shown))]


def block_of(process, thread):
    """What the base run loop calls out at a stop on the thread that runs main: the blocks in the
    callee-saved registers and on the stack of frames 1 and 2, with their code and their words;
    the registers of frame 0 that hold code; the instructions around the call; the first words
    of the run loop. Until round 12 this read x19 to x28 of frame 1 alone, and no stop reached
    it. Each part is read on its own, so one that fails costs its own lines."""
    lines = []
    loop = register(thread.GetFrameAtIndex(0), "x0")
    parts = (
        ("the blocks", lambda: [line for depth in (1, 2)
                                for line in blocks_in_registers(process, thread, depth, loop)
                                + blocks_on_stack(process, thread, depth, loop)]),
        ("the registers of frame 0", lambda: code_registers(thread)),
        ("the instructions of frame 1", lambda: instructions(thread, 1, 40)),
        ("the instructions of frame 2", lambda: instructions(thread, 2, 24, before=16)),
        ("the words of the run loop", lambda: words(process, loop, 16)),
    )
    for label, part in parts:
        try:
            got = part()
        except Exception:
            got = ["      %s could not be read:" % label + traceback.format_exc()]
        if got:
            lines.extend(got)
        elif label == "the blocks":
            lines.append("      no register and no word of the stack of frames 1 and 2 holds a block")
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
        # last stop of both lost samples, and no stop of any other sample). The thread is
        # judged by its own stack first, not by its index (round 12).
        judged, why = is_base_thread(names(thread, 24), thread.GetThreadID(), thread.GetIndexID())
        if judged:
            log("      the stop is on the thread that runs main (%s): the block being called out" % why)
            try:
                lines = block_of(process, thread)
            except Exception:
                lines = ["      the block could not be read:" + traceback.format_exc()]
            for line in lines:
                log(line)
        for line in loop_threads(process, thread, limit=40 if judged else 8, skip_idle=not judged):
            log(line)
    if kind in ("stop", "run") and number <= FULL_RUN_HITS:
        # What the threads outside the cooperative pool do at that moment, among them the thread
        # that runs main (round 13).
        try:
            for line in outside_the_pool(process):
                log(line)
        except Exception:
            log("      the threads outside the pool could not be listed:" + traceback.format_exc())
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
        main, depth = base_by_mark(S["process"])
        how = "among the threads outside the pool, its stack names the drain or the executor of the async main"
        if main is None:
            main, depth = base_thread(S["process"])
            how = "its stack names the drain of the async main at frame %d" % depth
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
        if runs:
            log("TRACE %d breakpoint(s) of kind run stay on every thread: the main run loop is run on threads of the pool too (rounds 11 and 12)" % len(runs))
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
