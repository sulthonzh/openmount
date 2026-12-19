# Evidence of branch test/evidence-dnc-macos-27; never merges.
#
# The tracer's own check, on a fake debugger. The stop that matters comes in about one sample
# of forty, so the code that reads it must not meet the debugger for the first time there
# (round 12 pushed a reading that no stop reached). The module of the debugger is replaced by
# a small fake: threads with frames and registers, memory as a dictionary, addresses resolved
# from a table. Three things are checked:
#   1. the judgement of a thread by its stack: on stacks recorded in rounds 11 and 12 (kept in
#      fixtures.json), on tampered copies of them, and on every stop of the directories of
#      traces that are named;
#   2. the report of a stop on the thread that runs main: the block, its code and its words,
#      the registers that hold code, the instructions, the run loop, the threads outside the
#      pool;
#   3. the report of an ordinary stop, of a run, and of a stop whose memory cannot be read.
#
# Run: python3 test_stoptracer.py [a directory of traces ...]
# STOPTRACER_PATH names another copy of the tracer, to see the check fail on a tampered one.
# The exit status is 1 when a check fails.
import contextlib
import glob
import importlib.util
import io
import json
import os
import re
import sys
import types

HERE = os.path.dirname(os.path.abspath(__file__))
TRACER = os.environ.get("STOPTRACER_PATH") or os.path.join(HERE, "stoptracer.py")
CODE, DATA = 12, 8


class SBError:
    def __init__(self, ok=True, text=""):
        self.ok, self.text = ok, text

    def Success(self):
        return self.ok

    def GetCString(self):
        return self.text


class Address:
    def __init__(self, load):
        self.load = load

    def GetLoadAddress(self, target=None):
        return self.load


class Named:
    def __init__(self, name):
        self.name = name

    def GetFileSpec(self):
        return self

    def GetFilename(self):
        return self.name


class Symbol:
    def __init__(self, name=None, kind=0, start=0):
        self.name, self.kind, self.start = name, kind, start

    def IsValid(self):
        return self.name is not None

    def GetName(self):
        return self.name

    def GetType(self):
        return self.kind

    def GetStartAddress(self):
        return Address(self.start)


class Where:
    def __init__(self, address):
        self.hits = [row for row in SYMBOLS if row[0] <= address < row[1]]

    def IsValid(self):
        return bool(self.hits)

    def GetSymbol(self):
        return Symbol(self.hits[0][3], self.hits[0][4], self.hits[0][0]) if self.hits else Symbol()

    def GetModule(self):
        return Named(self.hits[0][2]) if self.hits else Named("?")


class Value:
    def __init__(self, value):
        self.value = value

    def IsValid(self):
        return self.value is not None

    def GetValueAsUnsigned(self):
        return self.value or 0


class Frame:
    def __init__(self, module, pc, name, registers=None):
        self.module, self.pc, self.name = module, pc, name
        self.registers = registers or {}

    def IsValid(self):
        return self.name is not None

    def GetFunctionName(self):
        return self.name

    def GetPCAddress(self):
        return Address(self.pc)

    def GetModule(self):
        return Named(self.module)

    def FindRegister(self, name):
        return Value(self.registers.get(name))

    def GetSymbol(self):
        return Where(self.pc).GetSymbol()

    def GetSP(self):
        return self.registers.get("sp", 0)

    def GetCFA(self):
        return self.registers.get("cfa", 0)


class Thread:
    def __init__(self, tid, index, queue, frames, valid=True):
        self.tid, self.index, self.queue, self.frames, self.valid = tid, index, queue, frames, valid

    def IsValid(self):
        return self.valid

    def GetThreadID(self):
        return self.tid

    def GetIndexID(self):
        return self.index

    def GetQueueName(self):
        return self.queue

    def GetNumFrames(self):
        return len(self.frames)

    def GetFrameAtIndex(self, index):
        if 0 <= index < len(self.frames):
            return self.frames[index]
        return Frame(None, 0, None)

    def GetStopReason(self):
        return FAKE.eStopReasonBreakpoint


class Process:
    def __init__(self, threads, memory):
        self.threads, self.memory = threads, memory

    def GetNumThreads(self):
        return len(self.threads)

    def GetThreadAtIndex(self, index):
        if 0 <= index < len(self.threads):
            return self.threads[index]
        return Thread(0, 0, None, [], valid=False)

    def ReadUnsignedFromMemory(self, address, size, error):
        if address not in self.memory:
            error.ok, error.text = False, "not mapped"
            return 0
        error.ok, error.text = True, ""
        return self.memory[address]

    def ReadMemory(self, address, size, error):
        words = [address + offset for offset in range(0, size, 8)]
        if any(word not in self.memory for word in words):
            error.ok, error.text = False, "not mapped"
            return None
        error.ok, error.text = True, ""
        return b"".join(self.memory[word].to_bytes(8, "little") for word in words)


class Instruction:
    def __init__(self, address, mnemonic, operands):
        self.address, self.mnemonic, self.operands = address, mnemonic, operands

    def GetAddress(self):
        return Address(self.address)

    def GetMnemonic(self, target):
        return self.mnemonic

    def GetOperands(self, target):
        return self.operands


class Listing:
    def __init__(self, instructions):
        self.instructions = instructions

    def GetSize(self):
        return len(self.instructions)

    def GetInstructionAtIndex(self, index):
        return self.instructions[index]


class Target:
    def ResolveLoadAddress(self, address):
        return Where(address)

    def ReadInstructions(self, address, count):
        begin = address.load
        return Listing([Instruction(a, m, o) for a, m, o in LISTING if begin <= a < begin + 4 * count])


# The module of the debugger, as the tracer sees it. The numbers are those of the debugger for
# the states the tracer names and arbitrary for the rest.
FAKE = types.ModuleType("lldb")
for number, name in enumerate(("Invalid", "Unloaded", "Connected", "Attaching", "Launching", "Stopped",
                               "Running", "Stepping", "Crashed", "Detached", "Exited", "Suspended")):
    setattr(FAKE, "eState" + name, number)
FAKE.eStopReasonBreakpoint, FAKE.eStopReasonNone = 3, 0
FAKE.eSymbolTypeCode, FAKE.eSymbolTypeData = CODE, DATA
FAKE.SBError, FAKE.SBAddress = SBError, lambda address, target: Address(address)
sys.modules["lldb"] = FAKE
SPEC = importlib.util.spec_from_file_location("stoptracer", TRACER)
T = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(T)

# The world: the addresses of the dead sample 26 of round 11 where they are known (the main
# run loop), and made-up ones elsewhere.
LOOP, BLOCK, ITEM = 0x104798C30, 0x5000000000, 0x5000000100
CODE_OF_BLOCK, CLASS, CLASS_OF_OBJECT, OBJECT = 0x7FFFA000100, 0x7FFF80000000, 0x7FFF80000200, 0x600000100
CALL_OUT, DO_BLOCKS = 0x19B2A0000, 0x19B2B0000
CALL = CALL_OUT + 0x18
SYMBOLS = [
    (0x19B572274, 0x19B572280, "CoreFoundation", "CFRunLoopStop", CODE),
    (CALL_OUT, CALL_OUT + 0x40, "CoreFoundation", "__CFRUNLOOP_IS_CALLING_OUT_TO_A_BLOCK__", CODE),
    (DO_BLOCKS, DO_BLOCKS + 0x400, "CoreFoundation", "__CFRunLoopDoBlocks", CODE),
    (CODE_OF_BLOCK, CODE_OF_BLOCK + 0x20, "HIServices", "__27-[HIRunLoopSemaphore wait:]_block_invoke", CODE),
    (CLASS, CLASS + 8, "libsystem_blocks.dylib", "_NSConcreteMallocBlock", DATA),
    (CLASS_OF_OBJECT, CLASS_OF_OBJECT + 8, "HIServices", "_OBJC_CLASS_$_HIRunLoopSemaphore", DATA),
]
LISTING = [(CALL_OUT + 4 * k, m, o) for k, (m, o) in enumerate([
    ("pacibsp", ""), ("stp", "x20, x19, [sp, #-0x20]!"), ("stp", "x29, x30, [sp, #0x10]"),
    ("add", "x29, sp, #0x10"), ("mov", "x19, x0"), ("ldr", "x8, [x0, #0x10]"), ("blr", "x8")])]
MEMORY = {
    BLOCK: CLASS, BLOCK + 8: 0x42000000, BLOCK + 16: CODE_OF_BLOCK, BLOCK + 24: 0x7FFF80001000,
    BLOCK + 32: LOOP, BLOCK + 40: OBJECT, BLOCK + 48: 0, BLOCK + 56: 0x1234,
    OBJECT: CLASS_OF_OBJECT, ITEM: 0, ITEM + 8: BLOCK,
    0x16FD00080: BLOCK,
}
for k in range(16):
    MEMORY[LOOP + 8 * k] = 0x600000200 if k == 0 else 0

FIXTURES = json.load(open(os.path.join(HERE, "fixtures.json")))
DEAD = FIXTURES["dead"][0]
MAIN = Thread(354571, 1, "com.apple.main-thread", [
    Frame("CoreFoundation", 0x19B572274, DEAD[0], {"x0": LOOP, "x8": CODE_OF_BLOCK, "sp": 0x16FD00000}),
    Frame("CoreFoundation", CALL, DEAD[1], {"x19": BLOCK, "sp": 0x16FD00020, "cfa": 0x16FD00040}),
    Frame("CoreFoundation", DO_BLOCKS + 0x2A8, DEAD[2], {"x19": ITEM, "sp": 0x16FD00040, "cfa": 0x16FD00100}),
] + [Frame("libswift_Concurrency.dylib", 0x2C7DD0000 + 16 * k, name) for k, name in enumerate(DEAD[3:])])
LIVING = FIXTURES["living"][0]
POOL = Thread(LIVING["tid"], LIVING["index"], "com.apple.main-thread", [
    Frame("CoreFoundation", 0x19B572274, LIVING["names"][0], {"x0": LOOP})] +
    [Frame("HIServices", 0x1000 + 16 * k, name) for k, name in enumerate(LIVING["names"][1:])])
EVENT = Thread(27580, 59, None, [Frame("libsystem_kernel.dylib", 0x19A3B0000 + 4 * k, name) for k, name in enumerate([
    "mach_msg2_trap", "mach_msg", "__CFRunLoopServiceMachPort", "__CFRunLoopRun",
    "_CFRunLoopRunSpecificWithOptions", "_NSEventThread", "_pthread_start"])])
IDLE = Thread(0xF00000002, 2, None, [Frame("libsystem_kernel.dylib", 0x19A3B0000, "__workq_kernreturn")])
TARGET = Target()

FAILED = []
COUNT = 0


def check(condition, what):
    global COUNT
    COUNT += 1
    if not condition:
        FAILED.append(what)
        print("FAIL: " + what)


def report(threads, memory, thread, kind="stop"):
    process = Process(threads, memory)
    T.S.update({"target": TARGET, "process": process, "hits": {}, "main_loop": LOOP, "breakpoints": {}})
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        T.report(process, thread, kind, "a test")
    return out.getvalue()


# 1. The judgement of a thread.
BY_DRAIN = (True, "a frame names the drain or the executor of the async main")
BY_RUN = (True, "a frame names CFRunLoopRun, the run without a limit")
BY_ID = (True, "its id is not one of the cooperative pool")
for names, tid in zip(FIXTURES["dead"], FIXTURES["dead_ids"]):
    check(T.is_base_thread(names, tid, 1) == BY_DRAIN, "a dead stop is judged by the drain or the executor in its stack")
    short = [name for name in names if T.DRAIN not in name and "CFMainExecutor.run" not in name]
    check(T.is_base_thread(short, tid, 1) == BY_RUN, "without the drain and the executor, CFRunLoopRun in the stack judges it")
    shorter = ["CFRunLoopRunInMode" if name == "CFRunLoopRun" else name for name in short]
    check(T.is_base_thread(shorter, tid, 1) == BY_ID, "without any name of the drain, the id of the thread judges it")
    check(T.is_base_thread(shorter, 0xF00000001, 2) == (False, ""), "with no name, an id of the pool and index 2, it is not judged")
    check(T.is_base_thread(names, 0xF00000001, 2) == BY_DRAIN, "the stack alone judges it, whatever the id and the index")
for row in FIXTURES["living"]:
    check(T.is_base_thread(row["names"], row["tid"], row["index"]) == (False, ""), "a living stop of the pool is not judged")
    check(T.is_base_thread(row["names"], 354571, row["index"]) == BY_ID, "the same stack under an id outside the pool is judged")
    check(T.is_base_thread(row["names"] + ["CFRunLoopRun"], row["tid"], row["index"]) == BY_RUN,
          "CFRunLoopRun anywhere in the stack judges it")

HEAD = re.compile(r"^TRACE STOP number (\d+) epoch [\d.]+ \| thread (\d+) index (\d+) queue ")
FRAME = re.compile(r"^ {6}frame \d+: \S+ 0x[0-9a-f]+ (.*)$")


def stops_of(log):
    """The stops of a trace: the number, the thread id, the index and the names of the frames."""
    out, record, names = [], None, []
    for line in open(log, errors="replace"):
        head = HEAD.match(line)
        if head:
            if record:
                out.append(record + [names])
            record, names = [int(head.group(1)), int(head.group(2)), int(head.group(3))], []
            continue
        frame = FRAME.match(line.rstrip("\n"))
        if record and frame:
            names.append(frame.group(1))
        elif record and names:
            out.append(record + [names])
            record, names = None, []
    if record:
        out.append(record + [names])
    return out


for directory in sys.argv[1:]:
    fires, dead, stops = [], [], 0
    logs = sorted(glob.glob(os.path.join(directory, "lldb-*.log")),
                  key=lambda p: int(re.search(r"lldb-(\d+)\.log", p).group(1)))
    for log in logs:
        n = int(re.search(r"lldb-(\d+)\.log", log).group(1))
        found = stops_of(log)
        stops += len(found)
        result = open(os.path.join(directory, "suite-%d.log" % n), errors="replace").read()
        if "Test run with" not in result:
            dead.append(n)
            if found:
                fires.append((n, "last"))
        for number, tid, index, names in found:
            if T.is_base_thread(names, tid, index)[0] and (n, "last") not in fires:
                fires.append((n, number))
    expected = [(n, "last") for n in dead]
    print("%s: %d samples, dead %s, %d stops, judged %d: %s%s" % (
        directory, len(logs), dead, stops, len(fires), fires[:12], " ..." if len(fires) > 12 else ""))
    check(fires == expected, "the judged stops are the last stops of the dead samples, and nothing else, in " + directory)

# 2. The report of a stop on the thread that runs main.
text = report([MAIN, POOL, EVENT, IDLE], MEMORY, MAIN)
check("the stop is on the thread that runs main (a frame names the drain or the executor of the async main): "
      "the block being called out" in text, "the stop on the thread that runs main is named")
check("register x19 of frame 1: a block at 0x5000000000 (_NSConcreteMallocBlock)" in text, "the block in x19 of frame 1")
check("+16: 0x7fffa000100, the code of the block: HIServices: __27-[HIRunLoopSemaphore wait:]_block_invoke+0x0" in text,
      "the code of the block")
check("+32: 0x104798c30, the main run loop" in text, "a captured main run loop")
check("+40: 0x600000100, an object of class HIRunLoopSemaphore" in text, "a captured object")
check("the word at +8 of what register x19 of frame 2 holds: a block at 0x5000000000" in text,
      "the block behind an item of the list, in x19 of frame 2")
check("the stack of frame 2 at 0x16fd00080: a block at 0x5000000000" in text, "a block on the stack of frame 2")
check("register x8 of frame 0 holds code in HIServices: __27-[HIRunLoopSemaphore wait:]_block_invoke+0x0" in text,
      "the code in x8 of frame 0")
check("-> 0x19b2a0018: blr x8" in text and "0x19b2a0010: mov x19, x0" in text,
      "the instructions around the call, the one at the frame marked")
check("the run loop at 0x104798c30: +0:0x600000200" in text, "the words of the run loop")
check("threads outside the cooperative pool at that moment: 2" in text,
      "two threads outside the pool: the thread that runs main and the thread of AppKit")
check("outside the pool: thread 354571 index 1 queue com.apple.main-thread" in text, "the thread that runs main, listed")
check("outside the pool: thread 27580 index 59 queue ?: mach_msg2_trap <- mach_msg <- __CFRunLoopServiceMachPort" in text,
      "the thread of AppKit, listed with the top of its stack")
check("Traceback" not in text and "could not be read" not in text, "nothing failed to be read")

# 3. The other reports.
text = report([MAIN, POOL, EVENT, IDLE], MEMORY, POOL)
check("the stop is on the thread that runs main" not in text, "an ordinary stop of the pool is not read as one on the thread that runs main")
check("other threads inside a run loop at that moment: 2" in text, "the other threads inside a run loop are listed")
check("threads outside the cooperative pool at that moment: 2" in text, "the threads outside the pool are listed at an ordinary stop")
check("Traceback" not in text, "nothing failed at an ordinary stop")

text = report([MAIN, POOL, EVENT, IDLE], MEMORY, POOL, kind="run")
check("TRACE RUN number 1 " in text, "a run is reported")
check("threads outside the cooperative pool at that moment: 2" in text, "the threads outside the pool are listed at a run")

text = report([MAIN], {}, MAIN)
check("the stop is on the thread that runs main" in text, "the stop is named when nothing can be read")
check("no register and no word of the stack of frames 1 and 2 holds a block" in text, "no block is reported when there is none to read")
check("the words of the run loop at 0x104798c30 were not read" in text, "the run loop is reported as not read")
check("Traceback" not in text, "nothing raised when the memory is missing")

print("%s: %d checks, %d failed" % (os.path.basename(TRACER), COUNT, len(FAILED)))
sys.exit(1 if FAILED else 0)
