import CryptoKit
import Foundation

public enum TreeModelError: Error, Equatable {
    case badSchema
    case wrongInputCount
}

/// The exported FR1201R boosted tree (schema 1, written by `model/fr1201r/tree_json.py`), evaluated in Double.
/// A row goes left when `x[f] <= t`; missing inputs (NaN) are replaced by the `impute` means before the trees are walked.
/// Prediction = baseline + one leaf value per tree, summed in tree order (the same order as the Python evaluator).
public struct TreeModel: Decodable {
    public static let inputCount = 14

    public let inputs: [String]
    /// SHA-256 (hex) of the file's bytes, set by `load(from:)`; equals Python's `tree_json.file_sha256` of the same file.
    public private(set) var sha256: String = ""

    private let impute: [Double]
    private let baseline: Double
    private let trees: [[Node]]
    private let schema: Int

    private struct Node: Decodable {
        let v: Double?   // leaf value
        let f: Int?      // feature index
        let t: Double?   // threshold
        let l: Int?
        let r: Int?
    }

    private enum CodingKeys: String, CodingKey { case schema, inputs, impute, baseline, trees }

    public static func load(from url: URL) throws -> TreeModel {
        let data = try Data(contentsOf: url)
        var model = try JSONDecoder().decode(TreeModel.self, from: data)
        guard model.schema == 1 else { throw TreeModelError.badSchema }
        guard model.inputs.count == inputCount, model.impute.count == inputCount else { throw TreeModelError.wrongInputCount }
        try model.validateTrees()
        model.sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return model
    }

    /// Every walk must end: leaves carry a value, splits carry a feature in range and children that come later in the array.
    private func validateTrees() throws {
        guard !trees.isEmpty else { throw TreeModelError.badSchema }
        for tree in trees {
            guard !tree.isEmpty else { throw TreeModelError.badSchema }
            for (i, n) in tree.enumerated() where n.v == nil {
                guard let f = n.f, n.t != nil, let l = n.l, let r = n.r,
                      (0..<Self.inputCount).contains(f), l > i, r > i, l < tree.count, r < tree.count
                else { throw TreeModelError.badSchema }
            }
        }
    }

    /// The model's prediction for 14 inputs in `inputs` order; NaN entries are imputed. NaN when `x.count != 14`.
    public func predict(_ x: [Double]) -> Double {
        guard x.count == Self.inputCount else { return .nan }
        let filled = zip(x, impute).map { $0.isNaN ? $1 : $0 }
        var sum = baseline
        for tree in trees {
            var n = tree[0]
            while n.v == nil { n = tree[filled[n.f!] <= n.t! ? n.l! : n.r!] }
            sum += n.v!
        }
        return sum
    }
}
