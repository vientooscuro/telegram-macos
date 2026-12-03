import Foundation

precondition(MessageMarkerRendering.deleted("") == "🧹")
precondition(MessageMarkerRendering.deleted("✕") == "✕")
precondition(MessageMarkerRendering.edited("", fallback: "edited", primary: nil, deleted: false) == "edited")
precondition(MessageMarkerRendering.edited("✎", fallback: "edited", primary: nil, deleted: false) == "✎")
precondition(MessageMarkerRendering.edited("✎", fallback: "edited", primary: "edited today", deleted: false) == "edited today")
precondition(MessageMarkerRendering.edited("✎", fallback: "edited", primary: nil, deleted: true) == nil)
precondition(MessageMarkerRendering.edited("✎", fallback: "edited", primary: "edited today", deleted: true) == nil)
let primaryDeleted = MessageMarkerRendering.deleted("🧹") + " " + MessageMarkerRendering.primaryTimestamp(label: "edited today", time: "12:00", deleted: true)
precondition(primaryDeleted == "🧹 edited today 12:00")
precondition(MessageMarkerRendering.primaryTimestamp(label: "edited today", time: "12:00", deleted: false) == "12:00")
print("Message marker rendering checks passed")
