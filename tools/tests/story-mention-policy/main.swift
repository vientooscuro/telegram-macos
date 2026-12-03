import Foundation

precondition(!ForkStoryMentionPolicy.suppressesMention(hasMention: true, isReaction: false, enabled: false))
precondition(ForkStoryMentionPolicy.suppressesMention(hasMention: true, isReaction: false, enabled: true))
precondition(!ForkStoryMentionPolicy.suppressesMention(hasMention: false, isReaction: false, enabled: true))
precondition(!ForkStoryMentionPolicy.suppressesMention(hasMention: true, isReaction: true, enabled: true))
precondition(ForkStoryMentionPolicy.allowsStoryCreation(disabled: false))
precondition(!ForkStoryMentionPolicy.allowsStoryCreation(disabled: true))
