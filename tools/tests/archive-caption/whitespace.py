import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
bridge = (root / 'submodules/telegram-ios/submodules/TelegramCore/Sources/MessageSaving/MessageSavingBridge.swift').read_text()
start = bridge.index('\n', bridge.index('private static func displayText')) + 1
end = bridge.index('        for media in message.media {', start)
early = bridge[start:end]
flags = [line.strip().split(': ', 1)[1].rstrip(',') for line in bridge.splitlines()
         if 'isSyntheticText: message.text.' in line]
assert len(flags) == 2
source = '''import Foundation
struct Message { let text: String }
func displayText(_ message: Message) -> String? {
''' + early + '''    return nil
}
precondition(displayText(Message(text: "  hello\\n")) == "  hello\\n", "whitespace is part of the original caption")
precondition(displayText(Message(text: " \\n")) == " \\n", "whitespace-only text must be retained")
precondition(displayText(Message(text: "")) == nil)
''' + '\n'.join('precondition(!(' + flag + '), "whitespace-only text is not synthetic")' for flag in flags).replace('message.text', 'Message(text: " \\n").text') + '\n' + '\n'.join('precondition((' + flag + '), "empty text is synthetic")' for flag in flags).replace('message.text', 'Message(text: "").text') + '''
print("archive whitespace tests passed")
'''
with tempfile.TemporaryDirectory() as directory:
    path = pathlib.Path(directory)
    (path / 'main.swift').write_text(source)
    subprocess.run(['swiftc', str(path / 'main.swift'), '-o', str(path / 'test')], check=True)
    subprocess.run([str(path / 'test')], check=True)
