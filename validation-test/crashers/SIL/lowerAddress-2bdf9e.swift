// {"extraArgs":["-enable-sil-opaque-values"],"kind":"emit-sil","original":"5096d770","signature":"swift::lowerAddress(swift::SILPassManager*, swift::SILFunction*)","signatureAssert":"Assertion failed: (!getCallDestructure(apply) && \"replaceDirectResults deletes the destructure\"), function rewriteIndirectApply","signatureNext":"SILPassManager::runPassOnFunction"}
// RUN: not --crash %target-swift-frontend -emit-sil -o /dev/null -enable-sil-opaque-values %s
struct a<b>: ~Copyable {
}
class c {
  var d: a<c>
  var e: String
  var f: Int {
    @storageRestrictions(initializes: d, e)
    init {
    }
    get {
    }
  }
  init<g>(i: g, h: Int) {
    f = h
  }
}
