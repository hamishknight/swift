//
//  Fuzzing.swift
//  Swift
//
//  Created by Hamish on 01/06/2025.
//

import SwiftSyntax
import SwiftParser
import SwiftSyntaxFuzzing
import Foundation

final class FuzzingContext {
  private static let maxInputs = 1000
  private var cachedInputs: [FuzzerInput] = []
  private var maxLength: Int

  init(maxLength: Int) {
    self.maxLength = maxLength
  }

  func getOrCreateInput(from text: String) -> FuzzerInput {
    for idx in cachedInputs.indices where cachedInputs[idx].originalText == text {
      for i in (0 ..< idx).reversed() {
        cachedInputs.swapAt(i, i + 1)
      }
      return cachedInputs.first!
    }
    let cached = FuzzerInput(from: text)
    cachedInputs.insert(cached, at: 0)
    if cachedInputs.count > Self.maxInputs {
      cachedInputs.removeSubrange(Self.maxInputs...)
    }
    return cached
  }

  func mutating(_ text: String, seed: UInt32) -> String {
    getOrCreateInput(from: text).mutated(seed: seed, maxLength: maxLength)
  }

  func crossingOver(_ text: String, with donorText: String, seed: UInt32) -> String {
    let donor = getOrCreateInput(from: donorText)
    return getOrCreateInput(from: text).crossedOver(
      with: donor, seed: seed, maxLength: maxLength
    )
  }

  /// Copies `text` into a buffer from `malloc`, which the caller frees.
  static func export(
    _ text: String,
    to out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
    length outLen: UnsafeMutablePointer<Int>
  ) {
    var text = text
    text.withUTF8 { buffer in
      let ptr = malloc(buffer.count).assumingMemoryBound(to: CChar.self)
      memcpy(ptr, buffer.baseAddress!, buffer.count)
      out.pointee = ptr
      outLen.pointee = buffer.count
    }
  }
}

struct SourceKitRequest: Codable, Hashable {
  enum Kind: String, Codable {
    case complete, cursorInfo

    init?(index: Int) {
      let result: Self? = switch index {
      case 0:
          .complete
      case 1:
          .cursorInfo
      default: nil
      }
      guard let result else { return nil }
      self = result
    }

    var index: Int {
      switch self {
      case .complete:
        0
      case .cursorInfo:
        1
      }
    }
  }
  var kind: Kind
  var offset: Int
  var fileIdx: Int
}

let defaultJSONEncoder = {
  let encoder = JSONEncoder()
  encoder.outputFormatting = .sortedKeys
  return encoder
}()

struct FuzzHeader: Codable {
  var splits: [Int] = []
  var sourceKitRequests: [SourceKitRequest] = []
  var extraArgs: [String] = []
  /// Whether to compile each buffer in its own frontend job with
  /// `-primary-file`, instead of one whole-module job.
  var primaryFileJobs = false
  var extraOpts: [String: Any] = [:]

  init() {}

  init?(from str: some StringProtocol) {
    guard let result = try? JSONDecoder().decode(
      FuzzHeader.self, from: Data(str.utf8)
    ) else {
      return nil
    }
    self = result
  }

  struct CodingKeys: CodingKey, Hashable {
    var stringValue: String
    var intValue: Int? { nil }

    init?(stringValue: String) {
      self.stringValue = stringValue
    }
    init?(intValue: Int) {
      return nil
    }

    init(_ str: String) {
      self.stringValue = str
    }

    static let splits = Self("splits")
    static let sourceKitRequests = Self("sourceKitRequests")
    static let extraArgs = Self("extraArgs")
    static let primaryFileJobs = Self("primaryFileJobs")
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.splits = try container.decodeIfPresent([Int].self, forKey: .splits) ?? []
    self.sourceKitRequests = try container.decodeIfPresent([SourceKitRequest].self, forKey: .sourceKitRequests) ?? []
    self.extraArgs = try container.decodeIfPresent([String].self, forKey: .extraArgs) ?? []
    self.primaryFileJobs = try container.decodeIfPresent(Bool.self, forKey: .primaryFileJobs) ?? false
    let knownKeys: Set<CodingKeys> = [.splits, .sourceKitRequests, .extraArgs, .primaryFileJobs]
    for extraKey in container.allKeys where !knownKeys.contains(extraKey) {
      if let str = try? container.decode(String.self, forKey: extraKey) {
        extraOpts[extraKey.stringValue] = str
      } else if let dict = try? container.decode([String:String].self, forKey: extraKey) {
        extraOpts[extraKey.stringValue] = dict
      }
    }
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(splits, forKey: .splits)
    try container.encode(sourceKitRequests, forKey: .sourceKitRequests)
    try container.encode(extraArgs, forKey: .extraArgs)
    try container.encode(primaryFileJobs, forKey: .primaryFileJobs)
    for (key, value) in extraOpts {
      if let str = value as? String {
        try container.encode(str, forKey: CodingKeys(key))
      } else if let dict = value as? [String: String] {
        try container.encode(dict, forKey: CodingKeys(key))
      }
    }
  }

  var asTrivia: Trivia {
    [
      .lineComment(
        "// " + String(
          decoding: try! defaultJSONEncoder.encode(self), as: UTF8.self
        )
      ),
      .newlines(1)
    ]
  }
}

// MARK: - Mutator configuration

extension FuzzHeader {
  /// Whether `extraArgs` makes the frontend compile every buffer as a library
  /// file.
  var parsesAsLibrary: Bool {
    extraArgs.contains("-parse-as-library")
  }

  /// The language mode that `extraArgs` selects.
  var swiftVersion: Parser.SwiftVersion {
    // The frontend takes the last occurrence of the option.
    let optionIdx = extraArgs.indices.dropLast().last(where: {
      extraArgs[$0] == "-language-mode" || extraArgs[$0] == "-swift-version"
    })
    guard let optionIdx else {
      // The frontend's default language mode is 5.
      return .v5
    }
    switch extraArgs[optionIdx + 1].prefix(while: { $0 != "." }) {
    case "4":
      return .v4
    case "5":
      return .v5
    default:
      return .v6
    }
  }

  /// The configuration of the mutator for the buffer at `bufferIdx`.
  func mutatorConfiguration(
    forBuffer bufferIdx: Int
  ) -> SyntaxMutator.Configuration {
    // The frontend compiles buffer 0, main.swift, as the main file unless
    // -parse-as-library is passed. Every other buffer is a library file.
    let fileMode: SyntaxMutator.Configuration.FileMode =
      bufferIdx == 0 && !parsesAsLibrary ? .main : .library
    return SyntaxMutator.Configuration(
      swiftVersion: swiftVersion, fileMode: fileMode
    )
  }
}

final class FuzzerInput {
  let header: FuzzHeader
  let headerOffset: Int
  let trees: [SourceFileSyntax]
  let originalText: String
  let extraArgs: UnsafeMutableBufferPointer<UnsafeMutablePointer<CChar>>

  init(from text: String) {
    let newText: String
    (self.trees, self.header, newText) = Self.parse(text)
    self.headerOffset = text.utf8.count - newText.utf8.count
    self.originalText = text
    self.extraArgs = .allocate(capacity: header.extraArgs.count)
    for (idx, arg) in header.extraArgs.enumerated() {
      self.extraArgs.initializeElement(at: idx, to: arg.withCString { strdup($0) })
    }
  }
  deinit {
    for arg in extraArgs {
      free(arg)
    }
    extraArgs.deallocate()
  }
}

extension FuzzerInput {
  private static func takeFuzzHeader(_ text: String) -> (FuzzHeader, String) {
    guard text.hasPrefix("// {"), let newline = text.firstIndex(of: "\n"),
          let header = FuzzHeader(from: text.dropFirst(3)[..<newline]) else {
      return (FuzzHeader(), text)
    }
    return (header, String(text[text.index(after: newline)...]))
  }

  private static func getBufferSegments(
    _ splits: [Int], range: Range<Int>
  ) -> [Range<Int>] {
    let splitOffsets = [range.lowerBound] + splits.map { $0 + range.lowerBound } + [range.upperBound]
    return zip(splitOffsets, splitOffsets.dropFirst()).map { $0 ..< $1 }
  }

  var bufferSegments: [Range<Int>] {
    Self.getBufferSegments(
      header.splits, range: headerOffset ..< originalText.utf8.count
    )
  }

  private static func parse(
    _ text: String
  ) -> ([SourceFileSyntax], FuzzHeader, String) {
    let (header, text) = takeFuzzHeader(text)
    var subtrees: [Substring] = []
    let textUTF8 = text.utf8
    for range in getBufferSegments(header.splits, range: 0 ..< textUTF8.count) {
      // Would be quadratic if splits were proportional to length, but that's
      // currently not the case.
      let start = textUTF8.index(textUTF8.startIndex, offsetBy: range.lowerBound)
      let end = textUTF8.index(textUTF8.startIndex, offsetBy: range.upperBound)
      subtrees.append(text[start ..< end])
    }
    let trees = subtrees.map {
      Parser.parse(source: String($0), swiftVersion: header.swiftVersion)
    }
    return (trees, header, text)
  }

  private static func getTokenOffsets(_ tree: SourceFileSyntax) -> [Int] {
    var seenOffsets: Set<Int> = []
    var offsets: [Int] = []
    for token in tree.tokens(viewMode: .sourceAccurate)
    where token.tokenKind != .endOfFile {
      let start = token.positionAfterSkippingLeadingTrivia.utf8Offset
      let end = token.endPositionBeforeTrailingTrivia.utf8Offset
      for offset in [start, end] where seenOffsets.insert(offset).inserted {
        offsets.append(offset)
      }
    }
    return offsets
  }

  private static func getSourceKitRequests(
    offsets: [[Int]], using random: inout some RandomNumberGenerator
  ) -> [SourceKitRequest] {
    let joinedOffsets = offsets.flatMap {$0}
    if joinedOffsets.isEmpty {
      return []
    }
    // Aim to do an average of 1 request per 100 offsets, 10 reqs max.
    let tokenMul = 100
    let maxReqs = 10
    let precisionMul = 1_000_000
    let averageMul = max(tokenMul, joinedOffsets.count)
    let probMul = (precisionMul * (averageMul - tokenMul)) / averageMul

    // A mutation can leave a buffer empty, with no offset to pick.
    let fileIdxs = offsets.indices.filter { !offsets[$0].isEmpty }
    var selected: Set<SourceKitRequest> = []
    repeat {
      while selected.count < joinedOffsets.count {
        let fileIdx = fileIdxs.randomElement(using: &random)!
        let newOffset = offsets[fileIdx].randomElement(using: &random)!
        let req = SourceKitRequest(
          kind: .complete, offset: newOffset, fileIdx: fileIdx
        )
        if selected.insert(req).inserted { break }
      }
    } while selected.count < maxReqs &&
              Int.random(in: 0 ..< precisionMul, using: &random) < probMul

    return selected.sorted(by: { ($0.fileIdx, $0.offset) < ($1.fileIdx, $1.offset) })
  }

  private func getRandomExtraArgs(
    using random: inout some RandomNumberGenerator
  ) -> [String] {
    // 70% Swift 6, 25% Swift 5, 5% Swift 4
    let langMode = switch Int.random(in: 0 ..< 100, using: &random) {
    case 0 ..< 70: 6
    case 70 ..< 95: 5
    default: 4
    }
    var result: [String] = []
    result += ["-language-mode", "\(langMode)"]
    result.append("-experimental-allow-module-with-compiler-errors")
    // An input in library mode has no top-level code, so it must stay in
    // library mode.
    if header.parsesAsLibrary {
      result.append("-parse-as-library")
    }
    // 50% change to emit each supplementary output.
    if .random(using: &random) {
      result += ["-emit-module-path", "/dev/null"]
    }
    if .random(using: &random) {
      result += [
        "-enable-library-evolution", "-emit-module-interface-path", "/dev/null"
      ]
      if .random(using: &random) {
        result += ["-emit-private-module-interface-path", "/dev/null"]
      }
    }
//    if .random(using: &random) {
//      result += ["-index-store-path", "%t"]
//    }
    if .random(using: &random) {
      result += [
        "-cxx-interoperability-mode=default",
        "-emit-clang-header-min-access", "internal",
        "-emit-clang-header-path", "/dev/null"
      ]
    }
    return result
  }
}

// MARK: - Mutation

extension FuzzerInput {
  /// A mutant of this input with about `maxLength` bytes at most. The same
  /// input, `seed`, and `maxLength` give the same mutant.
  func mutated(seed: UInt32, maxLength: Int) -> String {
    var random = SyntaxMutator.SeededGenerator(seed: UInt64(seed))
    var header = self.header
    var buffers = Self.strippingLeadingTrivia(trees)

    // 1% chance of splitting or joining file.
    if Int.random(in: 0 ..< 100, using: &random) == 0 {
      buffers = Self.splittingOrJoining(buffers, header: header, using: &random)
    } else {
      // Choose the arguments first, so the mutant is valid in their language
      // mode.
      header.extraArgs = getRandomExtraArgs(using: &random)
      let bufferIdx = Int.random(in: buffers.indices, using: &random)
      let mutator = SyntaxMutator(
        configuration: header.mutatorConfiguration(forBuffer: bufferIdx)
      )
      buffers[bufferIdx] = mutator.mutate(
        buffers[bufferIdx],
        maxOutputBytes: maxBufferLength(bufferIdx, maxLength: maxLength),
        using: &random
      ).tree
    }
    return Self.encode(buffers, header: header, using: &random)
  }

  /// A mutant of this input that splices code from a buffer of `donor` into
  /// one of its buffers, with about `maxLength` bytes at most. The same inputs,
  /// `seed`, and `maxLength` give the same mutant.
  func crossedOver(
    with donor: FuzzerInput, seed: UInt32, maxLength: Int
  ) -> String {
    var random = SyntaxMutator.SeededGenerator(seed: UInt64(seed))
    var header = self.header
    var buffers = Self.strippingLeadingTrivia(trees)

    header.extraArgs = getRandomExtraArgs(using: &random)
    let bufferIdx = Int.random(in: buffers.indices, using: &random)
    let donorTree = donor.trees[Int.random(in: donor.trees.indices, using: &random)]
    let mutator = SyntaxMutator(
      configuration: header.mutatorConfiguration(forBuffer: bufferIdx)
    )
    buffers[bufferIdx] = mutator.crossOver(
      buffers[bufferIdx],
      donor: donorTree,
      maxOutputBytes: maxBufferLength(bufferIdx, maxLength: maxLength),
      using: &random
    ).tree
    return Self.encode(buffers, header: header, using: &random)
  }

  /// The size of the buffer at `bufferIdx` that keeps this input at
  /// `maxLength` bytes, if the header keeps its current size.
  private func maxBufferLength(_ bufferIdx: Int, maxLength: Int) -> Int {
    let otherBytes = originalText.utf8.count - bufferSegments[bufferIdx].count
    return max(0, maxLength - otherBytes)
  }

  /// Strips leading trivia from the first token in the first tree. This
  /// ensures we get rid of uninteresting trivia that is usually written at the
  /// top of fuzz inputs, e.g RUN lines.
  private static func strippingLeadingTrivia(
    _ trees: [SourceFileSyntax]
  ) -> [SourceFileSyntax] {
    var trees = trees
    trees[0].leadingTrivia = []
    return trees
  }

  /// The text of a buffer. It ends in a newline, so joining it with the next
  /// buffer cannot merge two tokens.
  private static func bufferText(_ tree: SourceFileSyntax) -> String {
    let text = tree.description
    return text.utf8.last == UInt8(ascii: "\n") ? text : text + "\n"
  }

  /// The input that holds `buffers`, with new splits and SourceKit requests in
  /// `header`.
  private static func encode(
    _ buffers: [SourceFileSyntax], header: FuzzHeader,
    using random: inout some RandomNumberGenerator
  ) -> String {
    var header = header
    // A mutation can give the first token leading trivia again.
    let buffers = strippingLeadingTrivia(buffers)
    let texts = buffers.map(bufferText)

    header.splits = []
    var splitOffset = 0
    for text in texts.dropLast() {
      splitOffset += text.utf8.count
      header.splits.append(splitOffset)
    }
    header.sourceKitRequests = getSourceKitRequests(
      offsets: buffers.map(getTokenOffsets), using: &random
    )
    // Always use primary-file jobs for multi-file inputs, they find the most
    // interesting cases.
    header.primaryFileJobs = buffers.count > 1

    var result = ""
    header.asTrivia.write(to: &result)
    for text in texts {
      result += text
    }
    return result
  }
}

// MARK: - Splitting and joining

extension FuzzerInput {
  /// Splits a single buffer in two, or joins multiple buffers into one.
  /// Returns `buffers` when a split would give a buffer parse errors.
  private static func splittingOrJoining(
    _ buffers: [SourceFileSyntax], header: FuzzHeader,
    using random: inout some RandomNumberGenerator
  ) -> [SourceFileSyntax] {
    guard buffers.count == 1 else {
      let joined = buffers.map(bufferText).joined()
      return [Parser.parse(source: joined, swiftVersion: header.swiftVersion)]
    }
    let file = buffers[0]
    let items = Array(file.statements)
    guard !items.contains(where: isFilePrivate) else {
      // Code that moves to the new buffer could no longer see a private
      // declaration that stays, or the other way around.
      return buffers
    }

    // Only a trailing run of declarations can move to the new buffer.
    var firstMovableIdx = items.endIndex
    while firstMovableIdx > items.startIndex,
          canMoveToLibraryFile(
            items[firstMovableIdx - 1], parsesAsLibrary: header.parsesAsLibrary
          ) {
      firstMovableIdx -= 1
    }
    let lowestSplitIdx = max(firstMovableIdx, 1)
    guard lowestSplitIdx < items.endIndex else {
      return buffers
    }
    let splitIdx = Int.random(
      in: lowestSplitIdx ..< items.endIndex, using: &random
    )

    // The new buffer needs the imports that the moved code may rely on.
    let imports = items[..<splitIdx].filter { $0.item.is(ImportDeclSyntax.self) }
    let kept = file.with(\.statements, CodeBlockItemListSyntax(items[..<splitIdx]))
    let moved = SourceFileSyntax(
      statements: CodeBlockItemListSyntax(imports + items[splitIdx...])
    )
    // Parse the text, so the new trees have correct positions. A moved item
    // that followed a ';' on the same line has no newline before it.
    let split = [kept, moved].map {
      Parser.parse(source: bufferText($0), swiftVersion: header.swiftVersion)
    }
    return split.contains(where: \.hasError) ? buffers : split
  }

  /// Whether `item` is a `private` or `fileprivate` declaration.
  private static func isFilePrivate(_ item: CodeBlockItemSyntax) -> Bool {
    guard let modifiers = item.item.asProtocol((any WithModifiersSyntax).self)?.modifiers else {
      return false
    }
    return modifiers.contains {
      $0.name.tokenKind == .keyword(.private) ||
        $0.name.tokenKind == .keyword(.fileprivate)
    }
  }

  /// Whether `item` stays valid when it moves from buffer 0 to a library file.
  private static func canMoveToLibraryFile(
    _ item: CodeBlockItemSyntax, parsesAsLibrary: Bool
  ) -> Bool {
    switch item.item.kind {
    case .actorDecl, .classDecl, .enumDecl, .extensionDecl, .functionDecl,
        .operatorDecl, .precedenceGroupDecl, .protocolDecl, .structDecl,
        .typeAliasDecl:
      return true
    case .variableDecl:
      // A variable in a main file is top-level code, which a library file
      // cannot hold, and which has different isolation in Swift 6.
      return parsesAsLibrary
    default:
      return false
    }
  }
}

// MARK: - C entry points

@_cdecl("swift_Fuzzing_getFuzzerInput")
public func getFuzzerInput(
  _ inputPtr: UnsafePointer<CChar>, _ inputCount: Int,
  _ rawContext: UnsafeMutableRawPointer
) -> UnsafeMutableRawPointer {
  let context = Unmanaged<FuzzingContext>.fromOpaque(rawContext).takeUnretainedValue()
  let inputBuffer = UnsafeRawBufferPointer(start: inputPtr, count: inputCount)
  let input = context.getOrCreateInput(from: String(decoding: inputBuffer, as: UTF8.self))
  // We can pass unretained since it's cached in the context, in principle it
  // could be evicted but that only ought to happen across inputs, which it
  // shouldn't be persisted across.
  return Unmanaged.passUnretained(input).toOpaque()
}

@_cdecl("swift_Fuzzing_getNumBuffers")
public func swift_Fuzzing_getNumBuffers(
  _ rawInput: UnsafeMutableRawPointer
) -> Int {
  let input = Unmanaged<FuzzerInput>.fromOpaque(rawInput).takeUnretainedValue()
  return input.trees.count
}

@_cdecl("swift_Fuzzing_getBuffer")
public func swift_Fuzzing_getBuffer(
  _ rawInput: UnsafeMutableRawPointer, _ inputPtr: UnsafePointer<CChar>,
  _ index: Int, _ outLen: UnsafeMutablePointer<Int>
) -> UnsafePointer<CChar> {
  let input = Unmanaged<FuzzerInput>.fromOpaque(rawInput).takeUnretainedValue()
  let r = input.bufferSegments[index]
  outLen.pointee = r.upperBound - r.lowerBound
  return inputPtr + r.lowerBound
}

@_cdecl("swift_Fuzzing_getNumSourceKitRequests")
public func swift_Fuzzing_getNumSourceKitRequests(
  _ rawInput: UnsafeMutableRawPointer
) -> Int {
  let input = Unmanaged<FuzzerInput>.fromOpaque(rawInput).takeUnretainedValue()
  return input.header.sourceKitRequests.count
}

@_cdecl("swift_Fuzzing_getSourceKitRequest")
public func swift_Fuzzing_getSourceKitRequest(
  _ rawInput: UnsafeMutableRawPointer, _ index: Int,
  _ outKind: UnsafeMutablePointer<Int>, _ outOffset: UnsafeMutablePointer<Int>,
  _ outBufferIdx: UnsafeMutablePointer<Int>
) {
  let input = Unmanaged<FuzzerInput>.fromOpaque(rawInput).takeUnretainedValue()
  let req = input.header.sourceKitRequests[index]
  outKind.pointee = req.kind.index
  outOffset.pointee = req.offset
  outBufferIdx.pointee = req.fileIdx
}

@_cdecl("swift_Fuzzing_getPrimaryFileJobs")
public func swift_Fuzzing_getPrimaryFileJobs(
  _ rawInput: UnsafeMutableRawPointer
) -> Bool {
  let input = Unmanaged<FuzzerInput>.fromOpaque(rawInput).takeUnretainedValue()
  return input.header.primaryFileJobs
}

@_cdecl("swift_Fuzzing_getExtraArgs")
public func swift_Fuzzing_getExtraArgs(
  _ rawInput: UnsafeMutableRawPointer, _ outCount: UnsafeMutablePointer<Int>
) -> UnsafePointer<UnsafeMutablePointer<CChar>> {
  let input = Unmanaged<FuzzerInput>.fromOpaque(rawInput).takeUnretainedValue()
  outCount.pointee = input.extraArgs.count
  return .init(input.extraArgs.baseAddress!)
}

@_cdecl("swift_Fuzzing_createFuzzingContext")
public func swift_Fuzzing_createFuzzingContext(
  _ maxLength: Int
) -> UnsafeMutableRawPointer {
  Unmanaged.passRetained(FuzzingContext(maxLength: maxLength)).toOpaque()
}

@_cdecl("swift_Fuzzing_mutateSyntax")
public func swift_Fuzzing_mutateSyntax(
  _ inputPtr: UnsafePointer<CChar>, _ inputCount: Int,
  _ rawContext: UnsafeMutableRawPointer, _ seed: UInt32,
  _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
  _ outLen: UnsafeMutablePointer<Int>
) {
  let context = Unmanaged<FuzzingContext>.fromOpaque(rawContext).takeUnretainedValue()
  let buffer = UnsafeRawBufferPointer(start: inputPtr, count: inputCount)
  let mutant = context.mutating(
    String(decoding: buffer, as: UTF8.self), seed: seed
  )
  FuzzingContext.export(mutant, to: out, length: outLen)
}

@_cdecl("swift_Fuzzing_crossOver")
public func swift_Fuzzing_crossOver(
  _ inputPtr: UnsafePointer<CChar>, _ inputCount: Int,
  _ donorPtr: UnsafePointer<CChar>, _ donorCount: Int,
  _ rawContext: UnsafeMutableRawPointer, _ seed: UInt32,
  _ out: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
  _ outLen: UnsafeMutablePointer<Int>
) {
  let context = Unmanaged<FuzzingContext>.fromOpaque(rawContext).takeUnretainedValue()
  let buffer = UnsafeRawBufferPointer(start: inputPtr, count: inputCount)
  let donorBuffer = UnsafeRawBufferPointer(start: donorPtr, count: donorCount)
  let mutant = context.crossingOver(
    String(decoding: buffer, as: UTF8.self),
    with: String(decoding: donorBuffer, as: UTF8.self),
    seed: seed
  )
  FuzzingContext.export(mutant, to: out, length: outLen)
}
