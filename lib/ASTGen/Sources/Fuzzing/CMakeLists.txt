add_pure_swift_host_library(swiftFuzzing STATIC
  CompilerArgs.swift
  CompilerArgsMenu.swift
  Fuzzing.swift

  DEPENDENCIES
    Foundation
    FoundationEssentials
    swift_StringProcessing

  SWIFT_DEPENDENCIES
    _CompilerRegexParser
    _CompilerSwiftSyntax
    _CompilerSwiftIfConfig
    _CompilerSwiftLexicalLookup
    _CompilerSwiftOperators
    _CompilerSwiftSyntaxBuilder
    _CompilerSwiftSyntaxFuzzing
    _CompilerSwiftParser
    _CompilerSwiftParserDiagnostics
    _CompilerSwiftDiagnostics
)
