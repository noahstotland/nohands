import Testing
import NoHandsCore

private let book: [ContactRecord] = [
    ContactRecord(id: "e1", givenName: "Emily", familyName: "Chen"),
    ContactRecord(id: "e2", givenName: "Emily", familyName: "Benchley"),
    ContactRecord(id: "s1", givenName: "Siobhán", familyName: "O'Neill"),
    ContactRecord(id: "c1", givenName: "Caitlin", familyName: "Moore"),
    ContactRecord(id: "n1", givenName: "Niamh", familyName: "Byrne"),
    ContactRecord(id: "k1", givenName: "Christine", familyName: "Park"),
    ContactRecord(id: "t1", givenName: "Tom", familyName: "Hale"),
    ContactRecord(id: "m1", givenName: "Morgan", familyName: "Reyes"),
    ContactRecord(id: "r1", givenName: "Robert", familyName: "Lang", nickname: "Bobby"),
    ContactRecord(id: "a1", organization: "Acme Dental"),
    ContactRecord(id: "k2", givenName: "Kieran", familyName: "Walsh"),
    ContactRecord(id: "m2", givenName: "Mark", familyName: "Hughes"),
]

/// Real recognizer misspellings of names find the person; a different name finds no one or only a weak match.
@Test func aSpokenNameFindsContactsBySpellingAndSound() {
    // (said, the ids found best first, the best one's score band: "exact", "spelling", "sound", "weak", or nil for none)
    let table: [(String, [String], String?)] = [
        ("Emily", ["e2", "e1"], "exact"),                // two Emilys: both, by name
        ("emily chen", ["e1"], "exact"),                 // the full name picks one
        ("Emily's", ["e2", "e1"], "exact"),
        ("Emilly", ["e2", "e1"], "spelling"),
        ("Shivon", ["s1"], "sound"),                     // Siobhan as the recognizer writes it
        ("Shavon", ["s1"], "sound"),
        ("siobhan oneill", ["s1"], "exact"),             // accents and apostrophes aside
        ("Katelyn", ["c1"], "sound"),                    // Caitlin
        ("Kaitlyn Moore", ["c1"], "sound"),
        ("Neeve", ["n1"], "weak"),                       // Niamh: a short key, so weak
        ("Kristine", ["k1"], "spelling"),
        ("Bobby", ["r1"], "exact"),                      // a nickname
        ("Bobby Lang", ["r1"], "exact"),
        ("Lang", ["r1"], "exact"),                       // a family name alone, 5 less (an organisation 10)
        ("acme dental", ["a1"], "exact"),
        ("Tim", ["t1"], "weak"),                         // a different short name: only weak
        ("Megan", ["m1"], "weak"),                       // Morgan: one sound apart, weak
        ("Zachary", [], nil),
        ("my boss", [], nil),                            // a relation is not a name (S9)
        ("", [], nil),
        ("Emily Zhang", [], nil),                        // a family name the user did not say matches no Emily
        ("Kiran", ["k2"], "spelling"),                   // Kieran: a slip that keeps the sound
        // Another name that only looks or sounds close asks (name-eval): a letter that adds a sound, a sounded final
        // vowel against a consonant, a family name alone that is not exact.
        ("Kiera", ["k2"], "weak"),
        ("Margo", ["m2", "m1"], "weak"),                 // Mark, and Morgan one sound apart
        ("Piran", ["k2", "n1"], "weak"),                 // Kieran by a sound, Niamh Byrne by her family name alone
        ("Christina", ["k1"], "weak"),                   // not Christine: a sounded a for a silent e
    ]
    for (said, ids, band) in table {
        let ranked = ContactMatch.rank(said, in: book)
        #expect(ranked.map(\.id) == ids, "\(said)")
        guard let top = ranked.first?.score else { #expect(band == nil, "\(said)"); continue }
        let got = top >= ContactMatch.exact - 10 ? "exact" : top >= ContactMatch.spelling - 5 ? "spelling"
            : top > ContactMatch.weakSound ? "sound" : "weak"
        #expect(got == band, "\(said): \(top)")
    }
    // Two equal matches are close (the user picks); a spelling slip beside an exact one is not.
    #expect(ContactMatch.close(ContactMatch.rank("Emily", in: book)).count == 2)
    let emilie = book + [ContactRecord(id: "e3", givenName: "Emilie")]
    #expect(ContactMatch.close(ContactMatch.rank("Emily", in: emilie)).map(\.id) == ["e2", "e1"])
}
