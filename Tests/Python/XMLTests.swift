//
//  Created by Anton Spivak
//

import _NIOFileSystem
import Python
import Testing

@Test
func xmlParsersReadFilesOutsideTheImportDirectory() async throws {
    try await withTemporaryDirectory { root in
        let directory = root.appending("directory")
        let source = directory.appending("document.xml")
        let other = root.appending("other.xml")
        try await FileSystem.shared.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
        )
        try await "<document><value>42</value></document>".write(toFileAt: source)
        try await "<additional/>".write(toFileAt: other)

        let runtime = try await Python::Runtime()
        let session = try await runtime.session(directory: directory.string)
        defer { await session.close() }

        try await session.set(source.string, forKey: "source")
        try await session.set(other.string, forKey: "other")

        let result = try await session.evaluate("""
        import _elementtree
        import xml.dom.minidom as dom
        import xml.etree.ElementTree as tree
        from xml.parsers import expat

        assert tree.XMLParser is _elementtree.XMLParser
        assert tree.parse(source).getroot().findtext('value') == '42'
        assert tree.parse(other).getroot().tag == 'additional'

        for path, name in [(source, 'document'), (other, 'additional')]:
            assert dom.parse(path).documentElement.tagName == name
            with open(path, 'rb') as file:
                assert expat.ParserCreate().ParseFile(file) == 1
        """)
        #expect(result.end == .finished)
    }
}

@Test
func xmlParserStateRemainsAfterFailure() async throws {
    let runtime = try await Python::Runtime()
    let session = try await runtime.session()
    defer { await session.close() }

    _ = try await session.evaluate("""
    import gc
    import xml.etree.ElementTree as tree
    from xml.parsers import expat

    element = tree.Element('root', {'value': 'original'})
    alias = element

    parser = tree.XMLParser()
    parser.feed('<root>')

    events = []
    raw = expat.ParserCreate()
    raw.StartElementHandler = lambda name, attributes: events.append(name)
    raw.Parse('<root>', False)
    """)

    try await session.requireFailure(evaluating: """
    element.set('value', 'changed')
    tree.SubElement(element, 'discarded')
    parser.feed('<discarded/></root>')
    parsed = parser.close()
    raw.Parse('<discarded/></root>', True)
    gc.collect()
    raise ValueError('XML state remains')
    """)

    let result = try await session.evaluate("""
    assert element is alias
    assert element.attrib == {'value': 'changed'} and element[0].tag == 'discarded'
    assert parsed[0].tag == 'discarded'
    assert events == ['root', 'discarded']
    try:
        raw.Parse('<retained/>', True)
    except expat.ExpatError:
        pass
    else:
        raise AssertionError('A finished parser was restored')
    assert tree.fromstring('<next/>').tag == 'next'
    """)
    #expect(result.end == .finished)
}
