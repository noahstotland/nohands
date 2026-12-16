import Testing
@testable import NoHandsCore

@Test func spokenArithmeticIsAnsweredOnlyForOneWholeOperation() {
    let table: [(String, String?)] = [
        ("What's 15 percent of 80?", "15 percent of 80 is 12"),
        ("what's 15% of 80", "15 percent of 80 is 12"),
        ("what is 12 times 7", "12 times 7 is 84"),
        ("how much is 250 divided by 4", "250 divided by 4 is 62.5"),
        ("What’s 18 plus 27?", "18 plus 27 is 45"),
        ("calculate 10 minus 13", "10 minus 13 is -3"),
        ("6 multiplied by 7", "6 times 7 is 42"),
        ("what is 10 over 3", "10 divided by 3 is 3.3333"),
        ("what's twelve times seven", "12 times 7 is 84"),
        ("one hundred and five plus forty two", "105 plus 42 is 147"),
        ("negative five times 2.5", "-5 times 2.5 is -12.5"),
        ("what is 1,000 x 3.", "1000 times 3 is 3000"),
        ("what is 0.1 plus 0.2", "0.1 plus 0.2 is 0.3"),
        ("what is 9 divided by 0", Arithmetic.divideByZero),
        ("what is 2 plus 3 times 4", nil),               // one operation only
        ("what is the weather", nil),
        ("what is 12 times", nil),
        ("click 3 times", nil),
        ("add 2 plus 2 to the list", nil),               // extra words
        ("what is two plus to", nil),                     // "to" is not a number here
        ("plus", nil),
    ]
    for (words, line) in table { #expect(Arithmetic.answer(words) == line, "\(words)") }
}
