import Foundation
import Supabase
import Testing
@testable import Boolaa

/// Polls (docs/boolaa-spec.md, "Polls"): vote merging, results, decoding, errors and strings.
@Suite("Polls")
struct PollsTests {
    let me = UUID(), bob = UUID(), carol = UUID()
    let message = UUID()
    let pizza = UUID(), sushi = UUID(), tacos = UUID()

    private func poll(multiple: Bool = false, closed: Date? = nil, id: UUID = UUID()) -> Poll {
        Poll(id: id, messageId: message, creatorId: bob, question: "Dinner?", multiple: multiple, closedAt: closed,
             options: [PollOption(id: tacos, position: 2, text: "Tacos"),
                       PollOption(id: pizza, position: 0, text: "Pizza"),
                       PollOption(id: sushi, position: 1, text: "Sushi")])
    }

    private func vote(_ p: Poll, _ option: UUID, by user: UUID, id: UUID = UUID()) -> PollVote {
        PollVote(id: id, pollId: p.id, optionId: option, userId: user)
    }

    // MARK: Vote merging

    @Test func singleChoiceSwitchesAndTakesBack() {
        #expect(PollRules.nextChoice(current: [], tapped: pizza, multiple: false) == [pizza])
        #expect(PollRules.nextChoice(current: [pizza], tapped: sushi, multiple: false) == [sushi], "switches")
        #expect(PollRules.nextChoice(current: [pizza], tapped: pizza, multiple: false) == [], "takes the vote back")
    }

    @Test func multipleChoiceToggles() {
        var choice: Set<UUID> = []
        choice = PollRules.nextChoice(current: choice, tapped: pizza, multiple: true)
        choice = PollRules.nextChoice(current: choice, tapped: sushi, multiple: true)
        #expect(choice == [pizza, sushi])
        choice = PollRules.nextChoice(current: choice, tapped: pizza, multiple: true)
        #expect(choice == [sushi])
        choice = PollRules.nextChoice(current: choice, tapped: sushi, multiple: true)
        #expect(choice.isEmpty)
    }

    @Test func applyMineReplacesOurRowsAndEchoesAreNoOps() {
        let p = poll()
        var set = PollSet()
        let old = UUID()
        set.replace(messages: [message], polls: [p], votes: [vote(p, pizza, by: me, id: old), vote(p, pizza, by: bob)])
        #expect(set.mine(poll: p.id, me: me) == [pizza])

        // Switch to sushi: vote_poll answers with the new row; the old one goes.
        let new = UUID()
        set.applyMine(poll: p.id, results: [PollVoteResult(id: new, optionId: sushi)], me: me)
        #expect(set.mine(poll: p.id, me: me) == [sushi])
        // The realtime echoes: INSERT of the new row and DELETE of the old one change nothing.
        let echoInsert = set.insertVote(vote(p, sushi, by: me, id: new))
        let echoDelete = set.removeVote(id: old)
        #expect(!echoInsert && !echoDelete)
        #expect(set.tally(poll: p.id, me: me)?.voters == 2)

        // Take it back.
        set.applyMine(poll: p.id, results: [], me: me)
        #expect(set.mine(poll: p.id, me: me).isEmpty)
        #expect(set.tally(poll: p.id, me: me)?.voters == 1)
    }

    @Test func multipleTogglesThroughApplyMine() {
        let p = poll(multiple: true)
        var set = PollSet()
        set.replace(messages: [message], polls: [p], votes: [])
        set.applyMine(poll: p.id, results: [PollVoteResult(id: UUID(), optionId: pizza)], me: me)
        let keep = UUID()
        set.applyMine(poll: p.id, results: [PollVoteResult(id: keep, optionId: pizza), PollVoteResult(id: UUID(), optionId: tacos)], me: me)
        #expect(set.mine(poll: p.id, me: me) == [pizza, tacos])
        set.applyMine(poll: p.id, results: [PollVoteResult(id: UUID(), optionId: tacos)], me: me)
        #expect(set.mine(poll: p.id, me: me) == [tacos])
        let tally = try! #require(set.tally(poll: p.id, me: me))
        #expect(tally.options.map(\.count) == [0, 0, 1])
        #expect(tally.voters == 1)
    }

    @Test func liveVotesOnlyForHeldPollsAndDeleteById() {
        let p = poll()
        var set = PollSet()
        set.replace(messages: [message], polls: [p], votes: [])
        let foreign = PollVote(id: UUID(), pollId: UUID(), optionId: pizza, userId: bob)
        let foreignAdded = set.insertVote(foreign)
        #expect(!foreignAdded, "a poll we don't hold is ignored")
        let id = UUID()
        let added = set.insertVote(vote(p, sushi, by: carol, id: id))
        #expect(added)
        let unknownRemoved = set.removeVote(id: UUID())
        #expect(!unknownRemoved, "an id we don't hold changes nothing")
        let removed = set.removeVote(id: id)
        #expect(removed)
        #expect(set.tally(poll: p.id, me: me)?.voters == 0)
    }

    @Test func optimisticOverrideAndRevert() {
        let p = poll()
        var set = PollSet()
        set.replace(messages: [message], polls: [p], votes: [vote(p, pizza, by: me), vote(p, sushi, by: bob)])
        // While switching to sushi, the tally shows the new choice; without the override (failure) it reverts.
        let optimistic = try! #require(set.tally(poll: p.id, me: me, override: [sushi]))
        #expect(optimistic.mine == [sushi])
        #expect(optimistic.options.map(\.count) == [0, 2, 0])
        let reverted = try! #require(set.tally(poll: p.id, me: me))
        #expect(reverted.mine == [pizza])
        #expect(reverted.options.map(\.count) == [1, 1, 0])
    }

    @Test func closingAndDeletingTheMessage() {
        let p = poll()
        var set = PollSet()
        set.replace(messages: [message], polls: [p], votes: [vote(p, pizza, by: bob)])
        let at = Date(timeIntervalSince1970: 100)
        set.close(poll: p.id, at: at)
        set.close(poll: p.id, at: Date(timeIntervalSince1970: 200))
        #expect(set.poll(forMessage: message)?.closedAt == at, "closing twice keeps the first time")
        set.dropMessage(message)
        #expect(set.poll(forMessage: message) == nil)
        #expect(set.votes.isEmpty)
    }

    // MARK: Results

    @Test func percentagesAreOfDistinctVoters() {
        let p = poll(multiple: true)
        var set = PollSet()
        // me: pizza + sushi, bob: pizza, carol: tacos → 3 voters.
        set.replace(messages: [message], polls: [p], votes: [
            vote(p, pizza, by: me), vote(p, sushi, by: me), vote(p, pizza, by: bob), vote(p, tacos, by: carol),
        ])
        let tally = try! #require(set.tally(poll: p.id, me: me))
        #expect(tally.voters == 3)
        #expect(tally.options.map(\.option.text) == ["Pizza", "Sushi", "Tacos"], "position order")
        #expect(tally.options.map(\.count) == [2, 1, 1])
        #expect(tally.options.map(\.percent) == [67, 33, 33])
        #expect(tally.options.map(\.mine) == [true, true, false])
        #expect(tally.options[0].voters == [me, bob])
    }

    @Test func nobodyVotedIsZeroPercent() {
        let p = poll()
        var set = PollSet()
        set.replace(messages: [message], polls: [p], votes: [])
        let tally = try! #require(set.tally(poll: p.id, me: me))
        #expect(tally.voters == 0)
        #expect(tally.options.allSatisfy { $0.share == 0 && $0.percent == 0 && !$0.mine })
        #expect(PollText.summary(voters: 0) == String(localized: "No votes yet"))
    }

    // MARK: Composer

    @Test func composerRules() {
        #expect(!PollRules.canSend(question: "", options: ["a", "b"]))
        #expect(!PollRules.canSend(question: "Q", options: ["a", " "]))
        #expect(!PollRules.canSend(question: "Q", options: ["Pizza", "pizza "]), "duplicates, case-insensitive")
        #expect(PollRules.canSend(question: " Q ", options: ["Pizza", "", "Sushi", ""]))
        #expect(!PollRules.canSend(question: String(repeating: "q", count: 201), options: ["a", "b"]))
        #expect(!PollRules.canSend(question: "Q", options: ["a", String(repeating: "b", count: 81)]))
        #expect(PollRules.cleanedOptions([" a ", "", "  ", "b"]) == ["a", "b"])
        #expect(PollRules.fields(after: ["a"]) == ["a", ""])
        #expect(PollRules.fields(after: ["a", "b"]) == ["a", "b", ""], "a new field when the last one gets text")
        #expect(PollRules.fields(after: ["a", ""]) == ["a", ""])
        #expect(PollRules.fields(after: Array(repeating: "x", count: 10)).count == 10, "up to 10")
        #expect(!PollRules.canRemove(fieldCount: 2) && PollRules.canRemove(fieldCount: 3))
    }

    @Test func previewsGetTheChartPrefix() {
        var m = ChatMessage(id: UUID(), bubbleId: UUID(), senderId: bob, content: "Pizza or sushi?", createdAt: .now)
        #expect(m.previewText == "Pizza or sushi?")
        m.kind = "poll"
        #expect(m.previewText == "📊 Pizza or sushi?")
        #expect(FeedCard.messageTitle(m) == "📊 Pizza or sushi?")
        let hit = SearchHit(kind: .chatMessage, id: m.id, title: nil, snippet: "Pizza or…", authorID: bob, authorName: "Bob",
                            createdAt: .now, eventAt: nil, matchedWords: ["pizza"])
        let other = SearchHit(kind: .chatMessage, id: UUID(), title: nil, snippet: "pizza tonight", authorID: bob, authorName: "Bob",
                              createdAt: .now, eventAt: nil, matchedWords: ["pizza"])
        let marked = SearchRules.markPolls([hit, other], pollMessageIDs: [m.id])
        #expect(marked.map(\.snippet) == ["📊 Pizza or…", "pizza tonight"])
    }

    // MARK: Decoding

    @Test func decodesPollRowsWithOptionsInPositionOrder() throws {
        let json = """
        [{"id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a01","message_id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a02",
          "creator_id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a03","question":"Pizza or sushi?","multiple":true,
          "closed_at":"2026-12-10T18:04:05.123456+00:00",
          "options":[{"id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a05","position":1,"text":"Sushi"},
                     {"id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a04","position":0,"text":"Pizza"}]},
         {"id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a11","message_id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a12",
          "creator_id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a03","question":"Open?","multiple":false,"closed_at":null,"options":[]}]
        """
        let polls = try BoolaaJSON.decoder.decode([Poll].self, from: Data(json.utf8))
        #expect(polls.count == 2)
        #expect(polls[0].options.map(\.text) == ["Pizza", "Sushi"])
        #expect(polls[0].multiple && polls[0].isClosed)
        #expect(!polls[1].multiple && !polls[1].isClosed)

        let votes = try BoolaaJSON.decoder.decode([PollVote].self, from: Data("""
        [{"id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a21","poll_id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a01",
          "option_id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a04","user_id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a03"}]
        """.utf8))
        #expect(votes.first?.optionId == polls[0].options[0].id)

        let mine = try BoolaaJSON.decoder.decode([PollVoteResult].self, from: Data("""
        [{"id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a31","option_id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a04"}]
        """.utf8))
        #expect(mine.count == 1)
        #expect(try BoolaaJSON.decoder.decode([PollVoteResult].self, from: Data("[]".utf8)).isEmpty)

        let created = try BoolaaJSON.decoder.decode(CreatePollResult.self, from: Data("""
        {"message_id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a02","poll_id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a01"}
        """.utf8))
        #expect(created.pollId == polls[0].id)

        let closed = try BoolaaJSON.decoder.decode(PollClosedRow.self, from: Data("""
        {"id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a01","bubble_id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a09","closed_at":"2026-12-10 18:04:05.12+00"}
        """.utf8))
        #expect(closed.closedAt != nil)
    }

    @Test func decodesTheMessageKind() throws {
        let row = """
        {"id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a02","bubble_id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a09",
         "sender_id":"6f1c2a52-6a39-4a8e-9d55-0b6b8f0c1a03","content":"Pizza or sushi?","kind":"poll",
         "created_at":"2026-12-10T18:04:05.123+00:00","image_path":null,"deleted_at":null,"mentions":[]}
        """
        let m = try BoolaaJSON.decoder.decode(ChatMessage.self, from: Data(row.utf8))
        #expect(m.isPoll)
        // Rows cached before polls have no kind: plain messages.
        let old = try BoolaaJSON.decoder.decode(ChatMessage.self, from: Data(row.replacingOccurrences(of: "\"kind\":\"poll\",", with: "").utf8))
        #expect(!old.isPoll && old.kind == nil)
    }
}

// MARK: - Errors and strings

private func pollBundle(_ lang: String) throws -> Bundle {
    let path = try #require(Bundle.main.path(forResource: lang, ofType: "lproj"), "\(lang).lproj missing from Boolaa.app")
    return try #require(Bundle(path: path))
}

@Suite("Polls: errors and strings")
struct PollStringsTests {
    @Test(arguments: [
        ("invalid poll", UserFacingError.invalidPoll),
        ("poll closed", .pollClosed),
        ("invalid poll vote", .generic),
        ("poll not found", .generic),
        ("only the poll creator can close it", .generic),
    ])
    func errorMapping(message: String, expected: UserFacingError) {
        #expect(UserFacingError.classify(PostgrestError(message: message)) == expected)
    }

    @Test func errorMessagesIn5Languages() throws {
        let expected: [String: (String, String)] = [
            "en": ("A poll needs a question and at least two different options.", "This poll is closed."),
            "ro": ("Un sondaj are nevoie de o întrebare și cel puțin două variante diferite.", "Sondajul e închis."),
            "fr": ("Un sondage a besoin d’une question et d’au moins deux options différentes.", "Ce sondage est fermé."),
            "es": ("Una encuesta necesita una pregunta y al menos dos opciones distintas.", "Esta encuesta está cerrada."),
            "it": ("Un sondaggio ha bisogno di una domanda e di almeno due opzioni diverse.", "Questo sondaggio è chiuso."),
        ]
        for (lang, (invalid, closed)) in expected {
            let bundle = try pollBundle(lang)
            #expect(bundle.localizedString(forKey: UserFacingError.invalidPoll.message.key, value: nil, table: nil) == invalid)
            #expect(bundle.localizedString(forKey: UserFacingError.pollClosed.message.key, value: nil, table: nil) == closed)
        }
    }

    @Test func stringsExistIn5Languages() throws {
        let table: [String: [String]] = [
            "Poll": ["Poll", "Sondaj", "Sondage", "Encuesta", "Sondaggio"],
            "New poll": ["New poll", "Sondaj nou", "Nouveau sondage", "Nueva encuesta", "Nuovo sondaggio"],
            "Question": ["Question", "Întrebare", "Question", "Pregunta", "Domanda"],
            "Ask something…": ["Ask something…", "Întreabă ceva…", "Pose une question…", "Pregunta algo…", "Chiedi qualcosa…"],
            "Options": ["Options", "Variante", "Options", "Opciones", "Opzioni"],
            "Allow multiple answers": ["Allow multiple answers", "Permite mai multe răspunsuri", "Autoriser plusieurs réponses", "Permitir varias respuestas", "Consenti più risposte"],
            "Send poll": ["Send poll", "Trimite sondajul", "Envoyer le sondage", "Enviar encuesta", "Invia sondaggio"],
            "Multiple answers": ["Multiple answers", "Mai multe răspunsuri", "Plusieurs réponses", "Varias respuestas", "Più risposte"],
            "Closed": ["Closed", "Închis", "Fermé", "Cerrada", "Chiuso"],
            "Poll closed": ["Poll closed", "Sondaj închis", "Sondage fermé", "Encuesta cerrada", "Sondaggio chiuso"],
            "No votes yet": ["No votes yet", "Niciun vot încă", "Aucun vote pour l’instant", "Aún no hay votos", "Ancora nessun voto"],
            "Close poll": ["Close poll", "Închide sondajul", "Fermer le sondage", "Cerrar encuesta", "Chiudi sondaggio"],
            "Close this poll?": ["Close this poll?", "Închizi sondajul?", "Fermer ce sondage ?", "¿Cerrar esta encuesta?", "Chiudere questo sondaggio?"],
            "No one can vote after that. The results stay.": ["No one can vote after that. The results stay.", "Nimeni nu mai poate vota după asta. Rezultatele rămân.", "Plus personne ne pourra voter. Les résultats restent.", "Nadie podrá votar después. Los resultados se quedan.", "Nessuno potrà più votare. I risultati restano."],
            "Votes": ["Votes", "Voturi", "Votes", "Votos", "Voti"],
            "No votes": ["No votes", "Niciun vot", "Aucun vote", "Sin votos", "Nessun voto"],
            "You": ["You", "Tu", "Toi", "Tú", "Tu"],
            "Selected": ["Selected", "Selectat", "Sélectionné", "Seleccionado", "Selezionato"],
            "Show who voted": ["Show who voted", "Vezi cine a votat", "Voir qui a voté", "Ver quién votó", "Vedi chi ha votato"],
        ]
        let langs = ["en", "ro", "fr", "es", "it"]
        for (key, values) in table {
            for (lang, value) in zip(langs, values) {
                let got = try pollBundle(lang).localizedString(forKey: key, value: "⟨missing⟩", table: nil)
                // "You" has no explicit English entry (the key is the text).
                #expect(got == value || (lang == "en" && got == "⟨missing⟩" && key == value), "\(key) [\(lang)]: \(got)")
            }
        }
        for (n, values) in [(3, ["Option 3", "Varianta 3", "Option 3", "Opción 3", "Opzione 3"])] {
            for (lang, value) in zip(langs, values) {
                #expect(String(localized: "Option \(n)", bundle: try pollBundle(lang), locale: Locale(identifier: lang)) == value)
            }
        }
        #expect(String(localized: "Remove option \(2)", bundle: try pollBundle("fr"), locale: Locale(identifier: "fr")) == "Supprimer l’option 2")
    }

    private func votes(_ n: Int, _ lang: String) throws -> String {
        String(localized: "\(n) votes", bundle: try pollBundle(lang), locale: Locale(identifier: lang))
    }

    @Test func votePlurals() throws {
        #expect(try votes(1, "en") == "1 vote")
        #expect(try votes(3, "en") == "3 votes")
        #expect(try votes(1, "ro") == "1 vot")
        #expect(try votes(2, "ro") == "2 voturi")
        #expect(try votes(19, "ro") == "19 voturi")
        #expect(try votes(20, "ro") == "20 de voturi")
        #expect(try votes(0, "fr") == "0 vote")
        #expect(try votes(2, "fr") == "2 votes")
        #expect(try votes(1, "es") == "1 voto")
        #expect(try votes(5, "es") == "5 votos")
        #expect(try votes(1, "it") == "1 voto")
        #expect(try votes(4, "it") == "4 voti")
    }

    @Test func optionAccessibilityLabel() throws {
        func label(_ lang: String, _ n: Int, _ p: Int) throws -> String {
            String(localized: "\("Pizza"), \(n) votes, \(p) percent", bundle: try pollBundle(lang), locale: Locale(identifier: lang))
        }
        #expect(try label("en", 2, 40) == "Pizza, 2 votes, 40 percent")
        #expect(try label("en", 1, 20) == "Pizza, 1 vote, 20 percent")
        #expect(try label("ro", 20, 40) == "Pizza, 20 de voturi, 40 la sută")
        #expect(try label("fr", 1, 50) == "Pizza, 1 vote, 50 pour cent")
        #expect(try label("es", 2, 40) == "Pizza, 2 votos, 40 por ciento")
        #expect(try label("it", 2, 40) == "Pizza, 2 voti, 40 percento")
    }
}
