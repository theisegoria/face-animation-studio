// Read independent native GLB outputs using only Foundation. No StudioKit,
// runtime reader or calibration functions participate in decoding this data.
import Foundation

typealias Object = [String:Any]

struct Model {
    let data: Data
    let json: Object
    let binary: Int
    let targets: [String]

    static func word(_ data: Data, _ offset: Int) -> UInt32 {
        data.withUnsafeBytes { UInt32(littleEndian:$0.loadUnaligned(fromByteOffset:offset,as:UInt32.self)) }
    }

    init(_ url: URL) throws {
        let bytes = try Data(contentsOf:url,options:.mappedIfSafe)
        precondition(bytes.count >= 28 && Self.word(bytes,0) == 0x46546c67 && Self.word(bytes,4) == 2)
        precondition(Self.word(bytes,8) == bytes.count && Self.word(bytes,16) == 0x4e4f534a)
        let end = 20+Int(Self.word(bytes,12))
        precondition(end <= bytes.count-8 && Self.word(bytes,end+4) == 0x004e4942)
        precondition(end+8+Int(Self.word(bytes,end)) == bytes.count)
        data = bytes
        binary = end+8
        json = try JSONSerialization.jsonObject(with:bytes.subdata(in:20..<end)) as! Object
        let meshes = json["meshes"] as! [Object], nodes = json["nodes"] as! [Object]
        precondition(meshes.count == 1 && nodes.count == 3 && nodes[0]["mesh"] as? Int == 0)
        precondition(nodes[2]["name"] as? String == "Head" && nodes[0]["skin"] as? Int == 0)
        targets = (meshes[0]["extras"] as! Object)["targetNames"] as! [String]
        precondition(targets.count == 52 && Set(targets).count == 52)
        let primitives = meshes[0]["primitives"] as! [Object]
        precondition(primitives.count == 6 && primitives.allSatisfy { ($0["targets"] as? [Object])?.count == 52 })
    }

    func animation(_ path: String, node: Int) -> (Data,Data) {
        let clip = (json["animations"] as! [Object]).last!
        let channel = (clip["channels"] as! [Object]).first { item in
            let target = item["target"] as! Object
            return target["node"] as? Int == node && target["path"] as? String == path
        }!
        let sampler = (clip["samplers"] as! [Object])[channel["sampler"] as! Int]
        precondition(sampler["interpolation"] as? String == "LINEAR")
        func values(_ key: String, _ width: Int) -> Data {
            let accessor = (json["accessors"] as! [Object])[sampler[key] as! Int]
            let view = (json["bufferViews"] as! [Object])[accessor["bufferView"] as! Int]
            precondition(accessor["componentType"] as? Int == 5126 && view["byteStride"] == nil)
            precondition(accessor["type"] as? String == (width == 1 ? "SCALAR" : "VEC4"))
            let start = binary+(view["byteOffset"] as? Int ?? 0)+(accessor["byteOffset"] as? Int ?? 0)
            let length = 4*width*(accessor["count"] as! Int)
            precondition(view["buffer"] as? Int == 0 && view["byteLength"] as? Int == length)
            return data.subdata(in:start..<(start+length))
        }
        return (values("input",1),values("output",path == "rotation" ? 4 : 1))
    }
}

guard CommandLine.arguments.count == 3 else { fatalError("Expected S11.glb and the check folder.") }
let root = URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
let original = try Model(URL(fileURLWithPath:CommandLine.arguments[1]))
try Data((original.targets.joined(separator:"\n")+"\n").utf8).write(to:root.appendingPathComponent("targets.txt"))
var expected = Data()
var rotation: Data?
for option in 0...3 {
    let model = try Model(root.appendingPathComponent("mode-\(option).glb"))
    precondition(original.targets == model.targets)
    let (times,weights) = model.animation("weights",node:0)
    let (keys,head) = model.animation("rotation",node:2)
    precondition(keys == times && times.count == 96*4 && weights.count == 96*52*4 && head.count == 96*4*4)
    for index in 0..<96 {
        let time = Float(bitPattern:Model.word(times,4*index))
        precondition(time == Float(min(1.58,Double(index)/60)))
    }
    if let rotation { precondition(head == rotation) }
    else { rotation = head }
    expected.append(weights)
}
try expected.write(to:root.appendingPathComponent("expected.bin"))
print("Read 96 keys in each of four native GLBs, with unchanged joint rotations and all six target layouts.")
