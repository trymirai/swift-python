//
//  Created by Anton Spivak
//

import _NIOFileSystem
import Python
import SystemPackage
import Testing

@Test
func historyKeepsSourcesAndActualFinalResults() async throws {
    let session = try await Python::Runtime().session(history: .init(outputs: .unlimited))
    defer { await session.close() }

    try await checkSourceIdentity(in: session)
    try await checkFinalExpressionResults(in: session)
    try await checkDisplayHooks(in: session)
}

private func checkSourceIdentity(in session: Python::Session) async throws {
    let firstSource = "data = {'count': 42}\nprint('ready')\ndata"
    let first = try await session.evaluate(firstSource)
    #expect(first.number == 1)
    #expect(first.output.stdout == "ready\n{'count': 42}\n")
    try await session.set(firstSource, forKey: "source")

    try await session.evaluateUnrecorded("""
    assert In[1] == source
    assert Out[1] is data
    Out[1]['count'] += 1
    assert data['count'] == 43
    assert list(In) == [1]
    assert not any(name.startswith('__swift_python_result__') for name in globals())
    """)
}

private func checkFinalExpressionResults(in session: Python::Session) async throws {
    let expressions = try await session.evaluate("1\n2")
    #expect(expressions.number == 2)
    #expect(expressions.output.stdout == "1\n2\n")

    _ = try await session.evaluate("print('printed')")
    _ = try await session.evaluate("assigned = 99")

    let awaited = try await session.evaluate("""
    import asyncio
    await asyncio.sleep(0, result=data)
    """)
    #expect(awaited.number == 5)
    try await session.evaluateUnrecorded("""
    assert Out[2] == 2
    assert 3 not in Out and 4 not in Out
    assert Out[5] is data
    assert list(In) == [1, 2, 3, 4, 5]
    """)

    let globals = try await session.evaluate("globals()")
    #expect(globals.number == 6)
    #expect(!globals.output.stdout.contains("__swift_python_result__"))
}

private func checkDisplayHooks(in session: Python::Session) async throws {
    let failure = try await session.requireFailure(evaluating: """
    class BadDisplay:
        def __repr__(self):
            raise ValueError('display failed')
    BadDisplay()
    """)
    #expect(failure.number == 7)
    try await session.evaluateUnrecorded("""
    assert Out[6] is globals()
    assert 7 not in Out
    assert not any(name.startswith('__swift_python_result__') for name in globals())
    """)

    try await session.evaluateUnrecorded("""
    import sys
    rendered = []

    def custom_displayhook(value):
        if value is not None:
            rendered.append(value)

    sys.displayhook = custom_displayhook
    """)

    let custom = try await session.evaluate("data")
    #expect(custom.number == 8)
    #expect(custom.output.stdout.isEmpty)
    try await session.evaluateUnrecorded("""
    assert Out[8] is data
    assert rendered == [data]
    assert sys.displayhook is custom_displayhook
    """)
}

// MARK: - Input and output retention

@Test
func historyInputRetentionOwnsAndReadsItsFiles() async throws {
    try await withTemporaryDirectory { root in
        let unrelated = root.appending("keep.txt")
        try await "keep".write(toFileAt: unrelated)

        let first = root.appending("1.py")
        let second = root.appending("2.py")
        let stdout = root.appending("stdout.txt")
        let stderr = root.appending("stderr.txt")

        let output = try openTestOutput(at: stdout)
        defer { try? output.close() }
        let errors = try openTestOutput(at: stderr)
        defer { try? errors.close() }
        let io = Python::Session.StandardIO(stdout: output, stderr: errors)
        let session = try await Python::Runtime().session(history: .latestOnly)
        try await withSession(session) { session in
            _ = try await session.evaluate("first = 1\nfirst", history: .init(path: first), io: io)
            let secondSource = "second = 2\nsecond"
            let reservation = try session.reserve()
            let execution = try await session.evaluate(
                secondSource,
                history: .init(reservation: reservation, path: second),
                io: io,
                committing: { try $0.seal() },
            )

            #expect(execution.number == reservation.number)
            #expect(execution.output.stdout.isEmpty)
            try await expectFileType(nil, at: first)
            #expect(try await readText(at: second) == secondSource)
            #expect(try await readText(at: stdout) == "1\n2\n")

            try await checkStoredSource(at: second, in: session)
        }

        #expect(try await readText(at: second) == "stored source")
        #expect(try await readText(at: stdout) == "1\n2\n")
        #expect(try await readText(at: stderr) == "")
        #expect(try await readText(at: unrelated) == "keep")
    }
}

private func checkStoredSource(at path: FilePath, in session: Python::Session) async throws {
    // An external edit must be visible through In[2].
    try await "stored source".write(
        toFileAt: path,
        options: .newFile(replaceExisting: true),
    )
    try await session.evaluateUnrecorded("""
    assert list(In) == [2]
    assert len(In) == 1
    assert In[2] == 'stored source'
    assert list(Out) == [2] and Out[2] == 2
    try:
        In[1]
    except KeyError:
        pass
    else:
        raise AssertionError('expired source is still indexed')
    """)
}

@Test
func historyUsesMemoryWithoutAHistoryFile() async throws {
    try await withTemporaryDirectory { root in
        let runtime = try await Python::Runtime()
        let session = try await runtime.session(
            directory: root.string,
            history: .init(outputs: .unlimited),
        )
        defer { await session.close() }

        try await session.recordNumbers(1 ... 36)
        try await session.evaluateUnrecorded("""
        assert len(In) == 36
        assert In[1] == '1' and In[36] == '36'
        assert len(Out) == 36
        assert Out[1] == 1 and Out[36] == 36
        """)
        #expect(try await ProjectFixture.directoryNames(at: root).isEmpty)
    }
}

@Test
func historyRequiresANewFileAndAnExistingParent() async throws {
    try await withTemporaryDirectory { root in
        let existing = root.appending("existing.py")
        let missing = root.appending("missing/input.py")
        let shared = root.appending("shared.py")
        try await "keep".write(toFileAt: existing)
        let output = try openTestOutput(at: shared)
        defer { try? output.close() }
        let session = try await Python::Runtime().session(
            history: .init(),
            io: .init(stdout: output),
        )
        defer { await session.close() }

        for path in [existing, missing, FilePath("relative.py"), shared] {
            await #expect(throws: (any Error).self) {
                try await session.evaluate("unexpected = True", history: .init(path: path))
            }
        }
        #expect(try await readText(at: shared).isEmpty)
        try await session.evaluateUnrecorded("""
        assert 'unexpected' not in globals()
        assert not In and not Out
        """)

        #expect(try await readText(at: existing) == "keep")
        try await expectFileType(nil, at: missing.removingLastComponent())
    }
}

@Test
func defaultHistoryRetainsEveryResultUntilReset() async throws {
    let session = try await Python::Runtime().session(history: .init())
    defer { await session.close() }

    try await session.recordNumbers(1 ... 40)
    _ = try await session.evaluate("""
    assert len(Out) == 40
    assert Out[1] == 1
    assert Out[40] == 40
    """)

    try await session.reset()
    _ = try await session.evaluate("assert not Out and In[1] == '1'")
}

@Test
func historyOutputEvictionReleasesPythonObjects() async throws {
    let session = try await Python::Runtime().session(history: .latestOnly)
    defer { await session.close() }

    try await session.evaluateUnrecorded("""
    import gc, weakref
    watched = []

    class Item:
        pass

    def make_item():
        item = Item()
        watched.append(weakref.ref(item))
        return item
    """)
    _ = try await session.evaluate("make_item()")
    _ = try await session.evaluate("make_item()")

    try await session.evaluateUnrecorded("""
    gc.collect()
    assert list(In) == [2] and In[2] == 'make_item()'
    assert list(Out) == [2]
    assert watched[0]() is None
    assert watched[1]() is Out[2]

    Out.clear()
    gc.collect()
    assert watched[1]() is None
    """)
}

// MARK: - Failed and interrupted evaluations

@Test
func historyStateRemainsAfterErrorsAndResets() async throws {
    let session = try await Python::Runtime().session(history: .init(outputs: .last(1)))
    defer { await session.close() }

    _ = try await session.evaluate("data = {'value': 1}\ndata")
    let failed = "Out.clear()\ndata['value'] = 9\nraise ValueError('failed')"
    let error = try await session.requireFailure(evaluating: failed)
    #expect(error.number == 2)

    await session.expectRejectedPublication("{'unpublished': True}")

    try await session.evaluateUnrecorded("""
    assert list(In) == [1, 2, 3]
    assert 'raise ValueError' in In[2]
    assert list(Out) == [3] and Out[3] == {'unpublished': True}
    assert data['value'] == 9
    """)

    try await session.reset()
    try await session.evaluateUnrecorded("""
    assert not Out
    assert list(In) == [1, 2, 3]
    assert 'data' not in globals()
    """)
    #expect(try await session.evaluate("4").number == 4)
}

@Test(.timeLimit(.minutes(1)))
func historyRecordsInterruptedAttempts() async throws {
    let pause = ExecutionPause()
    defer { pause.finish() }

    let session = try await historySession(pausingAt: pause)
    defer { await session.close() }

    _ = try await session.evaluate("from host import wait\n{'saved': True}")
    let reservation = try session.reserve()
    #expect(reservation.number == 2)

    let result = try await runUntilInterrupted(whenReady: pause.entered) {
        try await session.evaluate(
            "Out.clear()\nawait wait()",
            history: .init(reservation: reservation),
        )
    }
    #expect(result.number == 2)
    #expect(result.end == .stopped)

    try await session.evaluateUnrecorded("""
    assert list(In) == [1, 2]
    assert In[2].endswith('await wait()')
    assert not Out
    """)
}

@Test
func historySessionsAreIsolated() async throws {
    let runtime = try await Python::Runtime()
    let first = try await runtime.session(history: .init(outputs: .unlimited))
    let second = try await runtime.session(history: .init(outputs: .unlimited))
    defer {
        await first.close()
        await second.close()
    }

    _ = try await first.evaluate("'first'")
    _ = try await second.evaluate("'second'")
    try await first.evaluateUnrecorded("assert Out[1] == 'first'")
    try await second.evaluateUnrecorded("assert Out[1] == 'second'")

    await first.close()
    try await second.evaluateUnrecorded("assert Out[1] == 'second'")
}

@Test
func historyValidatesLimitsAndIsOffByDefault() async throws {
    let runtime = try await Python::Runtime()

    func expectInvalidLimit(_ history: Python::Session.History) async {
        await #expect(
            performing: { try await runtime.session(history: history) },
            throws: { String(describing: $0).contains("history entry limit must be positive") },
        )
    }

    for count in [-1, 0] {
        await expectInvalidLimit(.init(inputs: .last(count)))
        await expectInvalidLimit(.init(outputs: .last(count)))
    }

    let session = try await runtime.session()
    defer { await session.close() }
    try await session.evaluateUnrecorded("assert 'In' not in globals() and 'Out' not in globals()")
}

@Test
func historyNumbersAnAttemptWhoseInitializationFails() async throws {
    try await withTemporaryDirectory { root in
        let source = root.appending("input.py")
        let runtime = try await Python::Runtime()
        let session = try await runtime.session(
            .source("raise ValueError('startup failed')"),
            history: .init(),
        )
        defer { await session.close() }

        let error = try await session.requireFailure(
            evaluating: "'not reached'",
            history: .init(path: source),
        )
        #expect(error.number == 1)
        #expect(try await readText(at: source) == "'not reached'")
    }
}

@Test(arguments: [false, true])
func historyBindsToTheSelectedModuleNamespace(project: Bool) async throws {
    try await withTemporaryDirectory { root in
        try await """
        import asyncio
        await asyncio.sleep(0)

        def read_input(number):
            return In[number]

        def read_output(number):
            return Out[number]
        """.write(toFileAt: root.appending("workload.py"))

        let runtime = try await Python::Runtime()
        let startup: Python::Session.Startup = if project {
            .project(directory: root.string, module: "workload")
        } else {
            .module("workload")
        }
        let session = try await runtime.session(
            startup,
            importPaths: [root.string],
            history: .init(outputs: .unlimited),
        )
        defer { await session.close() }

        _ = try await session.evaluate("data = {'value': 1}\ndata")
        try await session.evaluateUnrecorded("""
        assert read_input(1) == "data = {'value': 1}\\ndata"
        assert read_output(1) is data
        """)
    }
}

// MARK: - History reservations

@Test
func historyReservationsPreserveNumbersAcrossGapsAndReset() async throws {
    let session = try await Python::Runtime().session(history: .init(outputs: .unlimited))
    defer { await session.close() }

    let first = try session.reserve()
    let unused = try session.reserve()
    let pending = try session.reserve()
    #expect([first.number, unused.number, pending.number] == [1, 2, 3])

    let result = try await session.evaluate("{'first': True}", history: .init(reservation: first))
    #expect(result.number == first.number)
    try await session.reset()

    let resumed = try await session.evaluate(
        "{'resumed': True}",
        history: .init(reservation: pending),
    )
    #expect(resumed.number == pending.number)
    try await session.evaluateUnrecorded("""
    assert list(In) == [1, 3]
    assert In[1] == "{'first': True}"
    assert In[3] == "{'resumed': True}"
    assert list(Out) == [3] and Out[3] == {'resumed': True}
    """)
    #expect(try await session.evaluate("4").number == 4)
}

@Test
func historyEvictsByExecutionOrderWhenReservationsRunOutOfOrder() async throws {
    let session = try await Python::Runtime().session(history: .latestOnly)
    defer { await session.close() }

    let first = try session.reserve()
    let second = try session.reserve()

    _ = try await session.evaluate("202", history: .init(reservation: second))
    _ = try await session.evaluate("101", history: .init(reservation: first))

    try await session.evaluateUnrecorded("""
    assert list(In) == list(Out) == [1]
    assert In[1] == '101'
    assert Out[1] == 101
    """)
}

@Test
func historyReservationsAreSingleUseAndSessionBound() async throws {
    let runtime = try await Python::Runtime()
    let first = try await runtime.session(history: .init())
    let second = try await runtime.session(history: .init())
    let disabled = try await runtime.session()
    defer {
        await first.close()
        await second.close()
        await disabled.close()
    }

    #expect(throws: (any Error).self) { try disabled.reserve() }

    let reservation = try first.reserve()
    await #expect(throws: (any Error).self) {
        try await second.evaluate("'foreign'", history: .init(reservation: reservation))
    }
    await #expect(throws: (any Error).self) {
        try await disabled.evaluate("'disabled'", history: .init(reservation: reservation))
    }

    await checkConcurrentClaims(of: reservation, in: first)

    #expect(try await first.evaluate("2").number == 2)
    #expect(try await second.evaluate("1").number == 1)

    await first.close()
    try expectPythonFailure(.closed) { _ = try first.reserve() }
}

private func checkConcurrentClaims(
    of reservation: Python::Session.Reservation,
    in session: Python::Session,
) async {
    let tasks = (0 ..< 2).map { _ in
        Task { try await session.evaluate("'once'", history: .init(reservation: reservation)) }
    }

    var successes = 0
    var failures = 0
    for task in tasks {
        do {
            let result = try await task.value
            #expect(result.number == reservation.number)
            successes += 1
        } catch {
            #expect(String(describing: error).contains("already been used"))
            failures += 1
        }
    }

    #expect(successes == 1)
    #expect(failures == 1)
}

@Test
func historyReservationsRemainSpentAfterPreparationAndExecutionFailures() async throws {
    try await withTemporaryDirectory { root in
        let session = try await Python::Runtime().session(history: .init())
        defer { await session.close() }

        let preparation = try session.reserve()
        await #expect(throws: (any Error).self) {
            try await session.evaluate(
                "'not reached'",
                history: .init(reservation: preparation, path: root.appending("missing/input.py")),
            )
        }

        let execution = try session.reserve()
        let error = try await session.requireFailure(
            evaluating: "raise ValueError('failed')",
            history: .init(reservation: execution),
        )
        #expect(error.number == 2)

        let publication = try session.reserve()
        await session.expectRejectedPublication(
            "'unpublished'",
            history: .init(reservation: publication),
        )

        for reservation in [preparation, execution, publication] {
            await session.expectSpent(reservation)
        }

        let result = try await session.evaluate("""
        assert list(In) == [2, 3, 4]
        assert Out == {3: 'unpublished'}
        42
        """)
        #expect(result.number == 4)
        try await session.evaluateUnrecorded("assert Out[4] == 42")
    }
}

@Test(.timeLimit(.minutes(1)))
func historyReservationDoesNotWaitForExecutionAndSurvivesQueuedCancellation() async throws {
    let pause = ExecutionPause()
    let session = try await historySession(pausingAt: pause)
    defer { await session.close() }

    let running = try await pause.runUntilPaused {
        try await session.evaluate("from host import wait\nawait wait()")
    }
    defer { running.cancel() }

    let reservation = try session.reserve()
    #expect(reservation.number == 2)

    await expectQueuedCancellation {
        try await session.evaluate("'cancelled'", history: .init(reservation: reservation))
    }

    pause.resume()
    #expect(try await running.value.number == 1)

    await session.expectSpent(reservation)

    let resumed = try session.reserve()
    #expect(resumed.number == 3)
    let result = try await session.evaluate(
        "assert list(In) == [1, 3]\n3",
        history: .init(reservation: resumed),
    )
    #expect(result.number == 3)
    try await session.evaluateUnrecorded("assert Out[3] == 3 and 2 not in Out")
}

// MARK: - HistoryPublicationError

private enum HistoryPublicationError: Error {
    case rejected
}

private extension Python::Session.History {
    static let latestOnly: Self = .init(inputs: .last(1), outputs: .last(1))
}

private func historySession(pausingAt pause: ExecutionPause) async throws -> Python::Session {
    try await Python::Runtime().session(moduleDefinitions: [pause.module()], history: .init())
}

private extension Python::Session {
    nonisolated func recordNumbers(
        _ numbers: ClosedRange<Int>,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) async throws {
        for number in numbers {
            let execution = try await evaluate(String(number))
            #expect(execution.number == number, sourceLocation: sourceLocation)
        }
    }

    nonisolated func expectRejectedPublication(
        _ source: String,
        history: History.Entry? = .init(),
        sourceLocation: SourceLocation = #_sourceLocation,
    ) async {
        await #expect(throws: HistoryPublicationError.self, sourceLocation: sourceLocation) {
            try await evaluate(
                source,
                history: history,
                committing: { _ in throw HistoryPublicationError.rejected },
            )
        }
    }

    nonisolated func expectSpent(
        _ reservation: Reservation,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) async {
        await #expect(throws: (any Error).self, sourceLocation: sourceLocation) {
            try await evaluate("'retry'", history: .init(reservation: reservation))
        }
    }
}

extension Python::Session {
    nonisolated func evaluateUnrecorded(
        _ source: String,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) async throws {
        let execution = try await evaluate(source, history: nil)
        #expect(execution.number == nil, sourceLocation: sourceLocation)
    }
}
