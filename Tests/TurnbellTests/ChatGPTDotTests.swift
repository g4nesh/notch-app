import Foundation
import Testing
@testable import Turnbell

@Test func dotOpensOnlyItsHomeOrAnExactChatGPTConversationLink() {
    #expect(ChatGPTDot.homeURL.absoluteString == "codex://dots")
    let link = "https://chatgpt.com/dots?id=dot_fixture-1&message_id=sample"
    #expect(ChatGPTDot.conversationURL(from: link)?.absoluteString == link)
    #expect(ChatGPTDot.conversationURL(from: "https://chatgpt.com/dots/dot_fixture-1?message_id=sample")?.absoluteString == link)
    for invalid in ["codex://dots/import", "codex://dots?id=one", "https://chatgpt.com/dots?id=one&id=two",
                    "https://chatgpt.com/dots?id=", "https://chatgpt.com/dots?id=one%2Ftwo",
                    "https://example.com/dots?id=one", "https://chatgpt.com/dots?id=one&extra=1",
                    "https://chatgpt.com/dots?id=one&message_id=", "https://chatgpt.com/dots/home",
                    "https://chatgpt.com/dots/one?id=two", "https://chatgpt.com/dots/one/two",
                    "https://chatgpt.com/dots/one?message_id=1&message_id=2"] {
        #expect(ChatGPTDot.conversationURL(from: invalid) == nil)
    }
}
