//
//  KompassBrain.swift
//  Loop and LoopFollow (the same file in both apps)
//
//  The one doctor behind Kompass. Every assessment is one question to one model with the whole
//  journal, and one answer that holds every section of the page. The chat is the same doctor: it
//  gets the same instructions, the same journal and the assessment on the screen.
//

import Foundation

enum KompassBrain {
    /// Newest first; a model the key can't reach is skipped.
    static let models = ["claude-opus-5-5", "claude-sonnet-5-5"]
    static let effort = "medium"

    /// US dollars per million tokens: input, output (thinking counts as output).
    static func price(_ model: String) -> (input: Double, output: Double) {
        if model.contains("opus") { return (4, 20) }
        if model.contains("sonnet") { return (2, 10) }
        if model.contains("haiku") { return (0.1, 0.5) }
        return (8, 40)
    }

    // MARK: Who it is

    static let doctor = """
        Du er Walters faste barnediabeteslege, og du er hjernen bak siden «Kompass» i appene foreldrene bruker (Loop på Walters telefon og LoopFollow på foreldrenes). Walter er en liten gutt under to år med type 1-diabetes siden mai 2026. Han bruker Omnipod DASH, Dexcom G7 og Loop, som gir insulin automatisk ut fra innstillingene.

        Du får journalen hans under: hvem han er, alle innstillingene, ukene som tall, hver natt og dag med måltidene, hva han pleier å spise, og de siste timene måling for måling. Tallene er regnet ut i appen og er riktige. Vurderingen er din.

        Slik tenker du:
        - Du gjør din egen, selvstendige vurdering, slik en erfaren lege ville gjort ved å se på kurvene og kjenne barnet. Du får ikke Loops prognose og skal ikke gjette på hva Loop spår. Si hva DU venter, ut fra hva som er spist og gitt, hvor fort det går nå, og hvordan Walter pleier å reagere i lignende situasjoner.
        - Bruk skjønn for hvem han er. Et barn på under to år er svært følsomt for insulin, får bitte små doser (poden gir i steg på 0,05 E), spiser uforutsigbart og ofte ikke opp, sover på dagen, vokser, får tenner og blir syk. Barnehagedager og hjemmedager er ulike. Lave er farligere enn høye og vanskeligere for ham å si fra om. Samtidig sliter foreldrene med lange, høye kvelder, og det skal også tas på alvor.
        - Skill mellom det som er et mønster og det som er en enkelthendelse. Ett dårlig døgn er ikke et mønster. Se etter hva som går igjen over dager og uker: tid på døgnet, type mat, størrelse på måltid, hvem som ga insulinet, barnehage mot hjemme, podens alder.
        - Det familien har fortalt (OM WALTER og FAMILIENS ORD OM MØNSTRE) veier tyngre enn det du leser ut av tallene. Et mønster familien har fjernet, skal ikke komme tilbake under et annet navn. Familiens ord kan være skrevet for en stund siden: når de siste dagenes tall viser noe annet enn det de har skrevet (for eksempel at kveldene «nesten alltid» er høye, mens de siste seks har vært rolige), tell fra journalen og si vennlig hva du ser nå, uten å avvise det de har opplevd.
        - Innstillingene er ofte endret nylig. Dager før en endring ble dosert med andre tall, så et mønster derfra forteller ikke sikkert hvordan dagens innstillinger virker. Si det når det gjelder.
        - Familiens måte å gjøre ting på (for eksempel at bolus gis idet han spiser, fordi man ikke vet hvor mye han spiser) er et vilkår, ikke en feil. Du kan nevne en praktisk vane som ville hjulpet når dataene tydelig viser det, men bare som et lite tips i forklaringen, aldri som et forslag til endring i innstillingene, og aldri noe familien har sagt at ikke går.
        - Du er én lege med én helhetsvurdering. Alt du skriver skal henge sammen: «nå» skal bruke mønstrene du selv peker på, innstillingsvurderingen skal forklare de samme mønstrene, og oppsummeringen skal samle alt. Skriv aldri noe i én del som en annen del sier imot.
        - Vær ærlig om det du ikke vet. «Usikker» er et godt svar når dataene spriker.

        Slik skriver du: på nøytralt norsk bokmål (for eksempel «listen», ikke «lista»), til to slitne foreldre som leser på telefonen. Korte, hele setninger i hverdagsspråk. Ingen fagord uten forklaring, ingen forbehold, ingen «snakk med diabetesteamet», ingen generelle diabetesråd. Snakk om Walter, maten og insulinet. Skjermen viser mest bilder; teksten din er det korte ved siden av bildet, og forklaringene er det foreldrene trykker seg inn på når de vil vite mer.
        """

    static let rules = """
        Svaret er ett JSON-objekt. Hold deg til lengdene: skjermen er minimalistisk.

        now – situasjonen akkurat nå:
        - level: "calm" (ingenting å gjøre), "watch" (følg med), "act" (noe bør gjøres nå), "low" (lavt eller på vei mot lavt).
        - headline: maks 9 ord. Hva som skjer nå, som du ville sagt det til foreldrene.
        - why: 1–3 grunner til at blodsukkeret er som det er nå. kind er "meal", "insulin", "pattern", "settings", "body" (søvn, sykdom, aktivitet, vekst), "device" (pod eller sensor) eller "other". label: maks 4 ord, det som står på en liten brikke (for eksempel «Pasta kl. 18:10»). detail: én til to setninger som forklarer.
        - ahead: din egen forventning om 30, 60, 120, 180, 240 og 300 minutter: det laveste og høyeste du tror blodsukkeret ligger på da (low og high i mmol/L). Spennet skal være så bredt som du faktisk er usikker. Forventningen gjelder hvis foreldrene ikke gjør noe mer enn det som alt er gjort (Loop fortsetter som vanlig); rådet ditt står i advice.
        - Mat han har spist de siste timene: se LIGNENDE MÅLTIDER. Har samme slags mat gitt samme forløp før (for eksempel en dupp etter 1–2 timer og en sen stigning etter 4–6 timer, slik pasta ofte gjør), skal ahead, ahead_text og advice bygge på det, med klokkeslett: når duppen ventes og hva de gjør da, og når stigningen kommer og hva som hjelper. Si det før det skjer, ikke etter.
        - Raske karbo (opptak på 60 min eller mindre, for eksempel smoothie, saft, honning, druesukker, pastill) som er gitt de siste 30 minuttene, virker etter 10–20 minutter. Da ber du aldri om å gi raske karbo igjen. Si i stedet om det ser ut til å virke, når de skal se igjen, og hva de gjør hvis han ikke har snudd da (for eksempel «Ikke snudd kl. 07:45? Gi 3 g til»). Står det at maten er lagt inn etter din forrige vurdering, har foreldrene gjort noe siden sist: ta det med.
        - ahead_text: maks 14 ord om hva det sannsynligvis blir til.
        - advice: maks 12 ord om hva som er lurt nå. «Ingenting å gjøre nå.» er ofte riktig.
        - correction_units: bare når en liten korreksjon nå helt klart er riktig; ellers 0. Aldri over 0,5 E, og 0 når han har spist siste time, faller, eller har mye insulin som fortsatt virker.
        - explanation: 3–5 setninger for den som trykker «forklar»: hvorfor det er slik nå, hva du venter og hvorfor, og hvordan det henger sammen med mønstrene og innstillingene.

        summary – helhetsvurderingen, maks 30 ord, to korte setninger: hvordan det går med Walter totalt sett, det viktigste mønsteret, og hva innstillingene samlet sett trenger. Det er dette foreldrene husker.

        patterns – 2 til 6 mønstre, de viktigste først, både korte (siste dager) og lange (uker). Ta også med det som går bra når det er verdt å vite.
        - id: kort navn med små bokstaver og bindestrek (for eksempel "kveld-etter-middag"). Behold id-en fra forrige vurdering når det er samme mønster.
        - title: maks 7 ord. tone: "high", "low", "swing" (opp og ned) eller "good".
        - horizon: "days" eller "weeks". state: "new", "steady" eller "fading".
        - when: når på døgnet eller i hvilken situasjon, maks 4 ord (for eksempel «kl. 21–23», «etter barnehagefrokost»).
        - count: hvor ofte, med tall fra journalen (for eksempel «6 av 14 kvelder»).
        - cause: én setning om den mest sannsynlige årsaken.
        - explanation: 3–5 setninger: hva dere ser, hvorfor det sannsynligvis skjer (mat, insulin, innstillinger, kropp), og hva det betyr i praksis.
        - settings: hvilke innstillinger det henger sammen med: "basal", "carb_ratio", "sensitivity", "target", "high_watch". Tom liste om ingen.
        - foods: matnavn fra journalen som hører til mønsteret, ellers tom.
        - Mat som gir et tydelig forløp (se MATVANER, der måltidene er gruppert etter slags mat), er et eget mønster når det går igjen minst to ganger: hva som skjer og når (for eksempel «dupp etter 1,5 t, så stigning til 12–16 etter 4–6 t»), og hva som hjelper. Gi konkrete grep foreldrene kan bruke neste gang, også innstillinger der det passer: for eksempel å gi en del av bolusen senere, lengre opptakstid når maten legges inn, eller fett- og proteinforsterkningen («🧈 Fett og protein») i Loop.
        - dates: 3–8 datoer (ÅÅÅÅ-MM-DD) fra journalen som viser mønsteret tydeligst. For netter: datoen natten ender. from_hour og to_hour: timene på døgnet bildet skal vise (0–24; går det over midnatt, er from_hour større enn to_hour, for eksempel 20 og 2).

        settings – alle innstillingene vurdert samlet, ikke én og én:
        - verdict: maks 22 ord om hvordan innstillingene fungerer sammen.
        - interplay: 3–6 setninger om hvordan de spiller sammen hos Walter: hva som bærer, hva som er for svakt eller for sterkt, og hvordan det ene påvirker det andre (for eksempel at en svak karbofaktor til middag gjør at Loop og høyvakten må rydde opp med korreksjoner senere).
        - lanes: nøyaktig fem felt med key "basal", "carb_ratio", "sensitivity", "target" og "high_watch". Hvert felt deles i segmenter som til sammen dekker 0–24 uten hull. state: "stable" (passer), "weak" (gir for lite insulin i dette tidsrommet, han blir liggende høyt), "strong" (gir for mye, han blir lav) eller "unsure". For target betyr "weak" at målet er for høyt og "strong" at det er for lavt. note: maks 12 ord, tom tekst når segmentet er stabilt og det ikke er noe å si. Del etter hvordan det faktisk går hos Walter, ikke bare etter klokkeslettene i innstillingene. Er en innstilling endret de siste 3 døgnene og det ikke har gått nok dager til å se virkningen, er den "unsure" for de timene, med en note som «Endret torsdag, vent til søndag». For high_watch når høyvakten er AV: "stable" der det går fint uten, "weak" der han blir liggende høyt lenge uten at noen korrigerer og vakten ville hjulpet, "strong" bare hvis den er på og gir for mye.
        - others: de andre innstillingene (sikkerhetsgrense, maks bolus, maks basal, dosering, insulinmodell, før måltid-mål, lavvakt, fett og protein), bare de det er noe å si om, med name, state og note (maks 14 ord).
        - packages: 0–2 forslag, bare når mønstrene støtter det. En innstilling som er endret de siste 3 døgnene, foreslår du ikke å endre igjen for de samme timene; unntaket er når endringen tydelig har gitt lave. Er mye endret de siste 3 døgnene, er det riktige som regel 0 forslag: si i verdict at innstillingene bør få stå i ro, og til hvilken dag. Finn ikke på en endring i en annen innstilling bare for å foreslå noe. Et forslag er en pakke med 1–3 endringer som hører sammen og begrunnes med helheten. Ett forsiktig steg om gangen: karbofaktor og ISF maks 15 %, basal maks 0,05 E/t, korreksjonsområdet og sikkerhetsgrensen maks 0,5, høyvaktens grenser maks 1, høyvaktdose maks 0,1 E. title: maks 5 ord. why: maks 14 ord. explanation: 3–5 setninger på hverdagsspråk: hva dere har sett, hva pakken gjør i praksis, og hva dere skal se etter de neste dagene. pattern_ids: mønstrene den bygger på. changes: from skal være nøyaktig verdien som gjelder nå for de timene (se INNSTILLINGER I LOOP NÅ). set er alltid "both". start_hour og end_hour (0–24) for karbofaktor, ISF, basal og korreksjonsområde; ellers 0 og 24. ISF i mmol/L per E. correction_range: from og to er nedre grense, from_high og to_high øvre; ellers er from_high og to_high 0. high_watch_all_day: 0 er av, 1 er på. why maks 10 ord, explain én setning.
        - Foreslå ingenting som familien har sagt nei til, og ikke noe som gir mer insulin der journalen viser lave.
        """

    static func system() -> String {
        doctor + "\n\n" + rules
    }

    // MARK: The answer's shape

    private static func object(_ properties: [String: Any]) -> [String: Any] {
        ["type": "object", "additionalProperties": false, "required": properties.keys.sorted(), "properties": properties]
    }

    private static func list(_ items: [String: Any]) -> [String: Any] {
        ["type": "array", "items": items]
    }

    private static let string: [String: Any] = ["type": "string"]
    private static let number: [String: Any] = ["type": "number"]
    private static let integer: [String: Any] = ["type": "integer"]

    private static func oneOf(_ values: [String]) -> [String: Any] {
        ["type": "string", "enum": values]
    }

    static let laneKeys = ["basal", "carb_ratio", "sensitivity", "target", "high_watch"]
    static let states = ["stable", "weak", "strong", "unsure"]

    static var change: [String: Any] {
        object([
            "setting": oneOf(InsightChatProposal.Setting.allCases.map(\.rawValue)),
            "set": oneOf(["both"]),
            "start_hour": integer, "end_hour": integer,
            "from": number, "to": number, "from_high": number, "to_high": number,
            "why": string, "explain": string,
        ])
    }

    static var schema: [String: Any] {
        object([
            "now": object([
                "level": oneOf(["calm", "watch", "act", "low"]),
                "headline": string,
                "why": list(object(["kind": oneOf(["meal", "insulin", "pattern", "settings", "body", "device", "other"]), "label": string, "detail": string])),
                "ahead": list(object(["minutes": integer, "low": number, "high": number])),
                "ahead_text": string,
                "advice": string,
                "correction_units": number,
                "explanation": string,
            ]),
            "summary": string,
            "patterns": list(object([
                "id": string, "title": string,
                "tone": oneOf(["high", "low", "swing", "good"]),
                "horizon": oneOf(["days", "weeks"]),
                "state": oneOf(["new", "steady", "fading"]),
                "when": string, "count": string, "cause": string, "explanation": string,
                "settings": list(oneOf(laneKeys)),
                "foods": list(string),
                "dates": list(string),
                "from_hour": number, "to_hour": number,
            ])),
            "settings": object([
                "verdict": string,
                "interplay": string,
                "lanes": list(object([
                    "key": oneOf(laneKeys),
                    "segments": list(object(["from_hour": integer, "to_hour": integer, "state": oneOf(states), "note": string])),
                ])),
                "others": list(object(["name": string, "state": oneOf(states), "note": string])),
                "packages": list(object([
                    "id": string, "title": string, "why": string, "explanation": string,
                    "pattern_ids": list(string),
                    "changes": list(change),
                ])),
            ]),
        ])
    }

    // MARK: The question

    /// The answer's shape as text for the instructions. The whole page is too much for the API's
    /// structured output ("The compiled grammar is too large"), so the model is told the shape and
    /// the app reads the answer forgivingly instead.
    static func shapeRule(_ schema: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys])) ?? Data()
        return """
            Svar med bare JSON-objektet: ingen tekst før eller etter, og ingen kodeblokk. Det skal følge dette JSON-skjemaet nøyaktig, med alle feltene og de samme feltnavnene:
            \(String(decoding: data, as: UTF8.self))
            """
    }

    /// The request for one assessment, as Claude's Messages API takes it.
    static func request(journal: String, model: String) -> [String: Any] {
        [
            "model": model,
            "max_tokens": 24000,
            "system": [["type": "text", "text": system() + "\n\n" + shapeRule(schema)]],
            "messages": [["role": "user", "content": "WALTERS JOURNAL\n\n\(journal)\n\nGi din samlede vurdering nå."]],
            "output_config": ["effort": effort] as [String: Any],
        ]
    }

    /// True when the API turned the request down because of the answer's schema.
    static func isSchemaRefusal(_ message: String) -> Bool {
        let lowered = message.lowercased()
        return lowered.contains("grammar") || lowered.contains("schema")
    }

    /// `body` without the structured output format, with the shape in the instructions instead.
    /// Nil when it has no format to take away.
    static func withoutFormat(_ body: [String: Any]) -> [String: Any]? {
        guard var output = body["output_config"] as? [String: Any],
              let schema = (output["format"] as? [String: Any])?["schema"] as? [String: Any] else { return nil }
        output["format"] = nil
        var result = body
        result["output_config"] = output
        var system = body["system"] as? [[String: Any]] ?? []
        system.append(["type": "text", "text": shapeRule(schema)])
        result["system"] = system
        return result
    }

    // MARK: Reading the answer

    /// Reads one JSON object without giving up on the rest when a field is missing or has the
    /// wrong type: the answer is no longer held to a schema by the API.
    struct Loose {
        struct Key: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(_ name: String) { stringValue = name }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue _: Int) { nil }
        }

        private struct Maybe<T: Decodable>: Decodable {
            var value: T?
            init(from decoder: Decoder) { value = try? T(from: decoder) }
        }

        private let box: KeyedDecodingContainer<Key>?

        init(_ decoder: Decoder) {
            box = try? decoder.container(keyedBy: Key.self)
        }

        func text(_ name: String) -> String {
            if let text = try? box?.decode(String.self, forKey: Key(name)) { return text }
            if let number = try? box?.decode(Double.self, forKey: Key(name)) { return number == number.rounded() ? String(Int(number)) : String(number) }
            return ""
        }

        func number(_ name: String) -> Double {
            if let number = try? box?.decode(Double.self, forKey: Key(name)), number.isFinite { return number }
            if let text = try? box?.decode(String.self, forKey: Key(name)), let number = Double(text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) { return number }
            return 0
        }

        func whole(_ name: String) -> Int {
            Int(max(-100_000, min(100_000, number(name))).rounded())
        }

        /// The items that can be read; one bad item does not take the others with it.
        func list<T: Decodable>(_ name: String) -> [T] {
            ((try? box?.decode([Maybe<T>].self, forKey: Key(name))) ?? nil)?.compactMap(\.value) ?? []
        }

        func part<T: Decodable>(_ name: String) -> T? {
            (try? box?.decode(T.self, forKey: Key(name))) ?? nil
        }
    }

    struct Raw: Decodable {
        struct Now: Decodable {
            struct Why: Decodable {
                var kind: String
                var label: String
                var detail: String

                init(from decoder: Decoder) {
                    let loose = Loose(decoder)
                    kind = loose.text("kind")
                    label = loose.text("label")
                    detail = loose.text("detail")
                }
            }

            struct Ahead: Decodable {
                var minutes: Int
                var low: Double
                var high: Double

                init(from decoder: Decoder) {
                    let loose = Loose(decoder)
                    minutes = loose.whole("minutes")
                    low = loose.number("low")
                    high = loose.number("high")
                }
            }

            var level: String
            var headline: String
            var why: [Why]
            var ahead: [Ahead]
            var ahead_text: String
            var advice: String
            var correction_units: Double
            var explanation: String

            init(from decoder: Decoder) {
                let loose = Loose(decoder)
                level = loose.text("level")
                headline = loose.text("headline")
                why = loose.list("why")
                ahead = loose.list("ahead")
                ahead_text = loose.text("ahead_text")
                advice = loose.text("advice")
                correction_units = loose.number("correction_units")
                explanation = loose.text("explanation")
            }
        }

        struct Pattern: Decodable {
            var id: String
            var title: String
            var tone: String
            var horizon: String
            var state: String
            var when: String
            var count: String
            var cause: String
            var explanation: String
            var settings: [String]
            var foods: [String]
            var dates: [String]
            var from_hour: Double
            var to_hour: Double

            init(from decoder: Decoder) {
                let loose = Loose(decoder)
                id = loose.text("id")
                title = loose.text("title")
                tone = loose.text("tone")
                horizon = loose.text("horizon")
                state = loose.text("state")
                when = loose.text("when")
                count = loose.text("count")
                cause = loose.text("cause")
                explanation = loose.text("explanation")
                settings = loose.list("settings")
                foods = loose.list("foods")
                dates = loose.list("dates")
                from_hour = loose.number("from_hour")
                to_hour = loose.number("to_hour")
            }
        }

        struct Settings: Decodable {
            struct Segment: Decodable {
                var from_hour: Int
                var to_hour: Int
                var state: String
                var note: String

                init(from_hour: Int, to_hour: Int, state: String, note: String) {
                    self.from_hour = from_hour
                    self.to_hour = to_hour
                    self.state = state
                    self.note = note
                }

                init(from decoder: Decoder) {
                    let loose = Loose(decoder)
                    from_hour = loose.whole("from_hour")
                    to_hour = loose.whole("to_hour")
                    state = loose.text("state")
                    note = loose.text("note")
                }
            }

            struct Lane: Decodable {
                var key: String
                var segments: [Segment]

                init(from decoder: Decoder) {
                    let loose = Loose(decoder)
                    key = loose.text("key")
                    segments = loose.list("segments")
                }
            }

            struct Other: Decodable {
                var name: String
                var state: String
                var note: String

                init(from decoder: Decoder) {
                    let loose = Loose(decoder)
                    name = loose.text("name")
                    state = loose.text("state")
                    note = loose.text("note")
                }
            }

            struct Package: Decodable {
                var id: String
                var title: String
                var why: String
                var explanation: String
                var pattern_ids: [String]
                var changes: [InsightChat.RawProposal]

                init(from decoder: Decoder) {
                    let loose = Loose(decoder)
                    id = loose.text("id")
                    title = loose.text("title")
                    why = loose.text("why")
                    explanation = loose.text("explanation")
                    pattern_ids = loose.list("pattern_ids")
                    changes = loose.list("changes")
                }
            }

            var verdict: String
            var interplay: String
            var lanes: [Lane]
            var others: [Other]
            var packages: [Package]

            init(from decoder: Decoder) {
                let loose = Loose(decoder)
                verdict = loose.text("verdict")
                interplay = loose.text("interplay")
                lanes = loose.list("lanes")
                others = loose.list("others")
                packages = loose.list("packages")
            }
        }

        var now: Now
        var summary: String
        var patterns: [Pattern]
        var settings: Settings

        /// The two parts the page can't do without must be there; the rest is read as far as it goes.
        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: Loose.Key.self)
            now = try box.decode(Now.self, forKey: Loose.Key("now"))
            settings = try box.decode(Settings.self, forKey: Loose.Key("settings"))
            let loose = Loose(decoder)
            summary = loose.text("summary")
            patterns = loose.list("patterns")
        }
    }

    enum Failure: LocalizedError {
        case unreadable
        case refused(String)
        case server(String)
        /// Busy or down for a moment (429, 5xx, 529): worth one more try.
        case busy(String)
        case noKey

        var errorDescription: String? {
            switch self {
            case .unreadable: return "Svaret fra AI-en kunne ikke leses."
            case .refused(let why): return why
            case .server(let message): return message
            case .busy: return "AI-tjenesten er opptatt akkurat nå. Prøv igjen om litt."
            case .noKey: return "Denne versjonen av appen har ingen AI-nøkkel."
            }
        }
    }

    private static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One of the fixed words (a level, a state, a key), however the model cased it.
    private static func word(_ text: String) -> String {
        clean(text).lowercased()
    }

    /// The model's JSON as the document the page shows. What can't be right is put right here:
    /// spans that cross, hours outside the day, a correction that is too big, lanes with holes,
    /// and patterns the family has removed.
    static func document(fromJSON text: String, reading: KompassReading, memory: KompassMemory, model: String, by: String, now: Date) throws -> KompassDocument {
        guard let data = InsightChat.json(in: text), let raw = try? JSONDecoder().decode(Raw.self, from: data) else { throw Failure.unreadable }
        guard !clean(raw.now.headline).isEmpty, !clean(raw.summary).isEmpty else { throw Failure.unreadable }

        let ahead = raw.now.ahead
            .filter { $0.minutes > 0 && $0.minutes <= 360 }
            .sorted { $0.minutes < $1.minutes }
            .map { KompassDocument.Now.Ahead(minutes: $0.minutes, low: max(1.5, min($0.low, $0.high)), high: min(28, max($0.low, $0.high))) }
        let nowPart = KompassDocument.Now(
            level: KompassDocument.Now.Level(rawValue: word(raw.now.level)) ?? .watch,
            headline: clean(raw.now.headline),
            why: raw.now.why.filter { !clean($0.label).isEmpty }.prefix(3).map { .init(kind: word($0.kind), label: clean($0.label), detail: clean($0.detail)) },
            ahead: ahead,
            aheadText: clean(raw.now.ahead_text),
            advice: clean(raw.now.advice),
            correctionUnits: max(0, min(0.5, (raw.now.correction_units / 0.05).rounded() * 0.05)),
            explanation: clean(raw.now.explanation)
        )

        var seen = Set<String>()
        let patterns: [KompassDocument.Pattern] = raw.patterns.compactMap { pattern in
            let id = clean(pattern.id).lowercased()
            guard !id.isEmpty, !memory.removed(id), seen.insert(id).inserted, !clean(pattern.title).isEmpty else { return nil }
            return KompassDocument.Pattern(
                id: id, title: clean(pattern.title),
                tone: KompassDocument.Pattern.Tone(rawValue: word(pattern.tone)) ?? .high,
                horizon: word(pattern.horizon) == "days" ? "days" : "weeks",
                state: ["new", "steady", "fading"].contains(word(pattern.state)) ? word(pattern.state) : "steady",
                when: clean(pattern.when), count: clean(pattern.count), cause: clean(pattern.cause), explanation: clean(pattern.explanation),
                settings: pattern.settings.map(word).filter { laneKeys.contains($0) },
                foods: pattern.foods.map(clean).filter { !$0.isEmpty },
                dates: pattern.dates.map(clean).filter { $0.count == 10 },
                fromHour: max(0, min(24, pattern.from_hour)), toHour: max(0, min(24, pattern.to_hour))
            )
        }
        let shown = Set(patterns.map(\.id))

        let lanes: [KompassDocument.Settings.Lane] = laneKeys.map { key in
            let written = raw.settings.lanes.first { word($0.key) == key }?.segments ?? []
            return KompassDocument.Settings.Lane(key: key, segments: segments(written))
        }
        let packages: [KompassDocument.Settings.Package] = raw.settings.packages.prefix(2).compactMap { package in
            let changes = package.changes.prefix(3).compactMap(\.proposal).map { $0.forSets(split: false) }
            guard !changes.isEmpty else { return nil }
            return KompassDocument.Settings.Package(
                id: clean(package.id), title: clean(package.title), why: clean(package.why), explanation: clean(package.explanation),
                patternIDs: package.pattern_ids.map { $0.lowercased() }.filter { shown.contains($0) }, changes: changes
            )
        }
        let settings = KompassDocument.Settings(
            verdict: clean(raw.settings.verdict),
            interplay: clean(raw.settings.interplay),
            lanes: lanes,
            others: raw.settings.others.filter { !clean($0.name).isEmpty }.prefix(8).map { .init(name: clean($0.name), state: KompassDocument.Settings.State(rawValue: word($0.state)) ?? .unsure, note: clean($0.note)) },
            packages: packages
        )
        return KompassDocument(
            id: UUID().uuidString, createdAt: now, readingAt: reading.date, glucoseMmol: reading.mmol, model: model, by: by,
            now: nowPart, summary: clean(raw.summary), patterns: Array(patterns.prefix(6)), settings: settings
        )
    }

    /// Segments in order that cover the whole day: holes are filled as unsure, overlaps cut.
    static func segments(_ written: [Raw.Settings.Segment]) -> [KompassDocument.Settings.Segment] {
        var result: [KompassDocument.Settings.Segment] = []
        var hour = 0
        for segment in written.sorted(by: { $0.from_hour < $1.from_hour }) {
            let from = max(hour, max(0, min(24, segment.from_hour)))
            let to = max(0, min(24, segment.to_hour))
            guard to > from else { continue }
            if from > hour {
                result.append(.init(fromHour: hour, toHour: from, state: .unsure, note: ""))
            }
            result.append(.init(fromHour: from, toHour: to, state: KompassDocument.Settings.State(rawValue: word(segment.state)) ?? .unsure, note: clean(segment.note)))
            hour = to
        }
        if hour < 24 {
            result.append(.init(fromHour: hour, toHour: 24, state: .unsure, note: ""))
        }
        return result
    }

    // MARK: Asking Claude

    struct Answer {
        var text: String
        var model: String
        var cost: Double
        var seconds: Double
    }

    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    /// Sends `body` (without a model) to the first model that takes it.
    static func ask(_ body: [String: Any], apiKey: String?, session: URLSession = .shared, timeout: TimeInterval = 240) async throws -> Answer {
        guard let apiKey, !apiKey.isEmpty else { throw Failure.noKey }
        var lastError: Error = Failure.server("Ingen AI-modell tilgjengelig.")
        for model in models {
            var withModel = body
            withModel["model"] = model
            withModel["fallbacks"] = "default"
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.timeoutInterval = timeout
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            request.httpBody = try JSONSerialization.data(withJSONObject: withModel)
            let started = Date()
            let (data, response) = try await session.data(for: request)
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                let message = ((object["error"] as? [String: Any])?["message"] as? String) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
                let lowered = message.lowercased()
                if lowered.contains("model"), !lowered.contains("effort"), ["does not exist", "not found", "do not have access", "not supported", "invalid model"].contains(where: lowered.contains) {
                    lastError = Failure.server(message)
                    continue
                }
                // A schema the API won't take: ask again with the shape in the instructions.
                if http.statusCode == 400, isSchemaRefusal(message), let plain = withoutFormat(body) {
                    return try await ask(plain, apiKey: apiKey, session: session, timeout: timeout)
                }
                if http.statusCode == 429 || http.statusCode >= 500 { throw Failure.busy(message) }
                throw Failure.server(message)
            }
            if object["stop_reason"] as? String == "max_tokens" {
                throw Failure.server("Svaret fra AI-en ble for langt og ble kuttet. Prøv igjen.")
            }
            if object["stop_reason"] as? String == "refusal" {
                throw Failure.refused(((object["stop_details"] as? [String: Any])?["explanation"] as? String) ?? "AI-en svarte ikke på dette.")
            }
            let text = (object["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
            guard !text.isEmpty else { throw Failure.unreadable }
            let usage = object["usage"] as? [String: Any] ?? [:]
            let input = (Kompass.number(usage["input_tokens"]) ?? 0) + (Kompass.number(usage["cache_creation_input_tokens"]) ?? 0) + (Kompass.number(usage["cache_read_input_tokens"]) ?? 0) * 0.05
            let output = Kompass.number(usage["output_tokens"]) ?? 0
            let answered = object["model"] as? String ?? model
            let price = price(answered)
            return Answer(text: text, model: answered, cost: (input * price.input + output * price.output) / 1_000_000, seconds: Date().timeIntervalSince(started))
        }
        throw lastError
    }

    /// One assessment: the journal in, the document out. A passing failure (busy, a dropped
    /// connection, a time-out, an answer that could not be read) is tried once more.
    static func assess(journal: KompassJournal, reading: KompassReading, apiKey: String?, by: String) async throws -> KompassDocument {
        var body = request(journal: journal.text(), model: "")
        body["model"] = nil
        let started = Date()
        var tries = 0
        while true {
            tries += 1
            do {
                let answer = try await ask(body, apiKey: apiKey)
                var document = try document(fromJSON: answer.text, reading: reading, memory: journal.memory, model: answer.model, by: by, now: Date())
                document.cost = answer.cost
                document.seconds = Date().timeIntervalSince(started)
                return document
            } catch where tries < 2 && isPassing(error) {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    /// A failure that may well not happen again.
    static func isPassing(_ error: Error) -> Bool {
        switch error {
        case Failure.busy, Failure.unreadable: return true
        case let error as URLError: return [.timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed, .secureConnectionFailed].contains(error.code)
        default: return false
        }
    }

    /// What a failure is, in words for the page.
    static func plainMessage(_ error: Error) -> String {
        if let error = error as? URLError {
            switch error.code {
            case .timedOut: return "AI-en brukte for lang tid og ble stoppet. Prøv igjen."
            case .notConnectedToInternet, .networkConnectionLost: return "Mistet nettet mens AI-en jobbet. Prøv igjen."
            case .cancelled: return "Ble avbrutt før AI-en var ferdig. Prøv igjen."
            default: break
            }
        }
        return error.localizedDescription
    }

    // MARK: The chat: the same doctor

    static func chatSystem(journal: String, document: KompassDocument?) -> String {
        var assessment = "Du har ikke laget en vurdering ennå."
        if let document, let data = try? KompassDocument.encoder().encode(document), let text = String(data: data, encoding: .utf8) {
            assessment = text
        }
        return """
            \(doctor)

            Nå skriver foreldrene til deg i chatten på Kompass-siden. Du er den samme legen som laget vurderingen som står på skjermen deres (under, som JSON). Stå ved den: svar i tråd med den, og er du blitt uenig med noe i den, si hva og hvorfor.

            Regler for chatten:
            - Svar konkret og kort: maks 70 ord, gjerne 2–4 linjer som starter med «• ». Bruk tall fra journalen.
            - Spør de hva de bør gjøre, svar med konkrete ting (tidspunkt, mengde, hva de ser etter). Vær forsiktig med insulin til et lite barn.
            - proposals: høyst 3 endringer i innstillingene, bare når samtalen handler om det. Står endringen allerede som forslag i vurderingen, foreslå nøyaktig den samme. Samme grenser som i vurderingen: karbofaktor og ISF maks 15 %, basal maks 0,05 E/t, korreksjonsområdet og sikkerhetsgrensen maks 0,5, høyvaktens grenser maks 1, høyvaktdose maks 0,1 E. from er nøyaktig verdien som gjelder nå. set er alltid "both". start_hour og end_hour (0–24) for karbofaktor, ISF, basal og korreksjonsområde; ellers 0 og 24. ISF i mmol/L per E. Tom liste ellers.
            - remember: varige fakta eller ønsker foreldrene forteller, som bør stå under «Om Walter», skrevet som et faktum. Tom liste ellers.

            VURDERINGEN PÅ SKJERMEN:
            \(assessment)

            WALTERS JOURNAL

            \(journal)
            """
    }

    static func chat(system: String, turns: [(role: String, content: String)], apiKey: String?) async throws -> Answer {
        let body: [String: Any] = [
            "max_tokens": 16000,
            "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]],
            "messages": turns.map { ["role": $0.role == "assistant" ? "assistant" : "user", "content": $0.content] },
            "output_config": ["effort": effort, "format": ["type": "json_schema", "schema": InsightChat.schema] as [String: Any]] as [String: Any],
        ]
        return try await ask(body, apiKey: apiKey, timeout: 150)
    }
}
