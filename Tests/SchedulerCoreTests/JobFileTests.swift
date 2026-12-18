import Foundation
import Testing
@testable import SchedulerCore

@Suite struct JobFileTests {
    func failure(_ text: String) -> JobFileError? {
        do {
            _ = try JobFile.decode(text, id: "x")
            return nil
        } catch {
            return error as? JobFileError
        }
    }

    @Test func readsAnEveryJob() throws {
        let job = try JobFile.decode("name: Check disk space\nrun: ~/scripts/check-disk.sh\nevery: 15m\n", id: "check-disk")
        #expect(job == Job(id: "check-disk", name: "Check disk space", run: "~/scripts/check-disk.sh", schedule: .every(minutes: 15)))
    }

    @Test func readsAnAtJobWithDaysAndPause() throws {
        let text = """
        name: Renew certificates
        run: ~/scripts/renew-certs.sh
        at: "09:30"
        days: [mon, Wednesday]
        enabled: false
        """
        let job = try JobFile.decode(text, id: "renew-certs")
        #expect(job.schedule == .at(TimeOfDay(hour: 9, minute: 30)!, days: [.mon, .wed]))
        #expect(job.enabled == false)
    }

    @Test func acceptsUnquotedTimesAndHourIntervals() throws {
        #expect(try JobFile.decode("name: a\nrun: b\nat: 09:30\n", id: "x").schedule == .at(TimeOfDay(hour: 9, minute: 30)!, days: []))
        #expect(try JobFile.decode("name: a\nrun: b\nevery: 2h\n", id: "x").schedule == .every(minutes: 120))
        #expect(try JobFile.decode("name: a\nrun: b\nevery: 45\n", id: "x").schedule == .every(minutes: 45))
    }

    @Test func argumentsAreAListAndRoundTrip() throws {
        let job = try JobFile.decode("name: a\nrun: b\nargs: [--all, \"Jane Doe\", 'it''s', 3]\n", id: "x")
        #expect(job.arguments == ["--all", "Jane Doe", "it's", "3"])
        #expect(try JobFile.decode("name: a\nrun: b\nargs:\n  - -v\n  - x y\n", id: "x").arguments == ["-v", "x y"])
        #expect(try JobFile.decode("name: a\nrun: b\nargs:\n", id: "x").arguments == [])
        #expect(failure("name: a\nrun: b\nargs: -v\n")?.line == 3)
        #expect(failure("name: a\nrun: b\nargs: [[x]]\n") != nil)

        var tricky = Job(id: "x", name: "a", run: "b", schedule: .manual)
        tricky.arguments = ["-v", "--out=/tmp/x", "two words", "", "a,b", "[x]", "#", "true", "say \"hi\"", "- dash"]
        let text = JobFile.encode(tricky)
        #expect(text.hasPrefix("name: a\nrun: b\nargs: [-v, --out=/tmp/x, two words, \"\", "))
        #expect(try JobFile.decode(text, id: "x").arguments == tricky.arguments)
        // No arguments, no line.
        #expect(!JobFile.encode(Job(id: "x", name: "a", run: "b", schedule: .manual)).contains("args"))
    }

    @Test func shellWordsSplitAndJoin() {
        #expect(ShellWords.split(#"--to "Jane Doe"  -v 'a "b"' c\ d"#) == ["--to", "Jane Doe", "-v", #"a "b""#, "c d"])
        #expect(ShellWords.split(#"x "" ''"#) == ["x", "", ""])
        #expect(ShellWords.split("  ") == [])
        #expect(ShellWords.split(#"say "hi"#) == nil)
        #expect(ShellWords.split(#"end\"#) == nil)
        let words = ["-v", "two words", "", "it's", #"a "b""#, "$HOME"]
        #expect(ShellWords.join(words) == #"-v 'two words' '' 'it'\''s' 'a "b"' '$HOME'"#)
        #expect(ShellWords.split(ShellWords.join(words)) == words)
    }

    @Test func allowsAJobWithNoScriptYet() throws {
        let job = try JobFile.decode("name: New job\nrun: \"\"\nevery: 60m\n", id: "new-job")
        #expect(job.run == "")
        #expect(job.scriptURL == nil)
        #expect(job.isSchedulable == false)
    }

    @Test func unknownKeyNamesTheLineAndSuggestsTheRightKey() {
        let error = failure("name: Check disk space\nrun: ~/scripts/check-disk.sh\nevry: 15m\n")
        #expect(error == JobFileError(line: 3, message: "Unknown key “evry”. Did you mean “every”?"))
        #expect(error?.description == "Line 3: Unknown key “evry”. Did you mean “every”?")
        #expect(failure("name: a\nrun: b\nevery: 5m\ncolour: red\n")?.message == "Unknown key “colour”.")
    }

    @Test func reportsWhatIsMissingOrWrong() {
        #expect(failure("")?.message == "The file is empty.")
        #expect(failure("- a\n- b\n")?.line == 1)
        #expect(failure("run: b\nevery: 5m\n")?.message == "Missing “name”.")
        #expect(failure("name:\nrun: b\nevery: 5m\n") == JobFileError(line: 1, message: "“name” has no value."))
        #expect(failure("name: a\nevery: 5m\n")?.message == "Missing “run”: the script to run.")
        #expect(failure("name: a\nrun: b\ndays: [mon]\n") == JobFileError(line: 3, message: "“days” only works together with “at”."))
        #expect(failure("name: a\nrun: b\nevery: 5m\nat: \"09:00\"\n") == JobFileError(line: 4, message: "Use either “every” or “at”, not both."))
        #expect(failure("name: a\nrun: b\nevery: soon\n")?.line == 3)
        #expect(failure("name: a\nrun: b\nevery: 0m\n")?.message == "“every” must be at least 1 minute.")
        #expect(failure("name: a\nrun: b\nat: \"25:00\"\n")?.line == 3)
        #expect(failure("name: a\nrun: b\nevery: 5m\ndays: [mon]\n") == JobFileError(line: 4, message: "“days” only works together with “at”."))
        #expect(failure("name: a\nrun: b\nat: \"09:00\"\ndays: [mon, funday]\n")?.message.hasPrefix("Unknown day “funday”") == true)
        #expect(failure("name: a\nrun: b\nevery: 5m\nenabled: maybe\n")?.line == 4)
        #expect(failure("name: a\nname: b\nrun: c\nevery: 5m\n")?.message.contains("more than once") == true)
    }

    @Test func brokenYamlCarriesALine() {
        let error = failure("name: a\nrun: [unclosed\nevery: 5m\n")
        #expect(error != nil)
        #expect(error?.line != nil)
        #expect(error?.message.hasPrefix("Not valid YAML") == true)
    }

    @Test func writesTheAgreedFormat() {
        let every = Job(id: "check-disk", name: "Check disk space", run: "~/scripts/check-disk.sh", schedule: .every(minutes: 15))
        #expect(JobFile.encode(every) == "name: Check disk space\nrun: ~/scripts/check-disk.sh\nevery: 15m\n")
        let at = Job(
            id: "renew-certs", name: "Renew certificates", run: "~/scripts/renew-certs.sh",
            schedule: .at(TimeOfDay(hour: 9, minute: 30)!, days: [.mon]), enabled: false
        )
        #expect(JobFile.encode(at) == "name: Renew certificates\nrun: ~/scripts/renew-certs.sh\nat: \"09:30\"\ndays: [mon]\nenabled: false\n")
        let weekdays = Job(id: "x", name: "x1", run: "/a", schedule: .at(TimeOfDay(hour: 7, minute: 5)!, days: Weekday.weekdays))
        #expect(JobFile.encode(weekdays).contains("days: [mon, tue, wed, thu, fri]"))
    }

    @Test(arguments: [
        "Check disk space", "Backup: photos", "Michael's job", "true", "42", "  padded  ", "#hashtag", "- dash",
        "Café run", "quote \" and \\ slash", "tab\there", "a, b", "~", "colon:nospace", "100%", "",
    ])
    func namesAndPathsSurviveARoundTrip(_ value: String) throws {
        let name = value.trimmingCharacters(in: .whitespaces).isEmpty ? "n" : value
        let job = Job(id: "x", name: name, run: value, schedule: .every(minutes: 5))
        let decoded = try JobFile.decode(JobFile.encode(job), id: "x")
        #expect(decoded.name == name.trimmingCharacters(in: .whitespaces))
        #expect(decoded.run == value.trimmingCharacters(in: .whitespaces))
    }

    @Test func slugs() {
        #expect(JobStore.slug("Renew certificates") == "renew-certificates")
        #expect(JobStore.slug("  Café — run #2 ") == "cafe-run-2")
        #expect(JobStore.slug("!!!") == "job")
    }
}
