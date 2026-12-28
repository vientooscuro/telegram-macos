from pathlib import Path


def standalone_wire(source: Path, model: str) -> str:
    coding = (source / 'DocumentMessages/DocumentWireCoding.swift').read_text().replace('import DocumentRecords\n', '')
    while '    public mutating func preview(' in coding:
        start = coding.index('    public mutating func preview(')
        coding = coding[:start] + coding[coding.index('\n    }', start) + len('\n    }'):]
    wire = (source / 'DocumentXPC' / model).read_text().split('public extension DocumentClient {')[0]
    return coding + '\n' + wire.replace('import DocumentMessages\n', '')
