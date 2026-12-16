import AppKit
import Foundation
@testable import StudioKit

/// A second renderer omits only the eye and cornea draw ranges. A pixel
/// that changes between these two passes sees one of those four surfaces.
@MainActor private final class EyeCheck {
    let complete = Renderer()
    let skin = Renderer()
    let size = 1440
    let filtered: RigSurface
    let source: RigSurface

    init(_ mesh: Mesh) throws {
        let eyes: Set<String> = ["Eye_L","Eye_R","Cornea_L","Cornea_R"]
        guard let surface = mesh.surface, surface.parts.count == 6,
              Set(surface.parts.map(\.name)) == eyes.union(["Head_Skin","Teeth"]) else {
            throw StudioError("Expected the six S-11 primitive ranges.")
        }
        source = surface
        filtered = RigSurface(uv:surface.uv,parts:surface.parts.filter { !eyes.contains($0.name) })
        complete.camera = Camera(yaw:0,pitch:0,zoom:2.34)
        skin.camera = complete.camera
    }

    func render(_ mesh: Mesh,_ label: String,save: Bool = false) throws -> (pixels:[UInt32],left:Int,right:Int) {
        guard mesh.surface === source else { throw StudioError("S-11 surface changed.") }
        let full = try complete.offscreen(mesh,size:size)
        let hidden = try skin.offscreen(Mesh(vertices:mesh.vertices,surface:filtered),size:size)
        var left = 0, right = 0
        for i in full.indices where full[i] != hidden[i] {
            // In this frontal view the character's left is on screen right.
            if i % size >= size/2 { left += 1 } else { right += 1 }
        }
        print(label,"visible eye pixels",left,right)
        if save,let folder = ProcessInfo.processInfo.environment["FACE_BLINK_RESULTS"] {
            let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            let data = full.withUnsafeBytes { Data($0) }
            guard let space = CGColorSpace(name:CGColorSpace.sRGB),
                  let provider = CGDataProvider(data:data as CFData),
                  let image = CGImage(width:size,height:size,bitsPerComponent:8,bitsPerPixel:32,
                        bytesPerRow:size*4,space:space,bitmapInfo:CGBitmapInfo(rawValue:info),provider:provider,
                        decode:nil,shouldInterpolate:false,intent:.defaultIntent),
                  let crop = image.cropping(to:CGRect(x:280,y:120,width:880,height:300)),
                  let png = NSBitmapImageRep(cgImage:crop).representation(using:.png,properties:[:]) else {
                throw StudioError("Could not save a blink proof.")
            }
            try png.write(to:URL(fileURLWithPath:folder).appendingPathComponent(label+".png"),options:.withoutOverwriting)
        }
        return (full,left,right)
    }
}

@main struct S11Blinks {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let rig = try FaceRig(contentsOf:URL(fileURLWithPath:"Examples/S11.glb"))
        let calibration = try rig.contactCalibration()
        let check = try EyeCheck(rig.mesh(Pose()))
        let option = S11Fit(blinks:true)
        var project = Project()
        project.input = try Data(contentsOf:URL(fileURLWithPath:"Examples/Prosody.speech-info.json"))
        project["seed"] = 42
        for emotion in ["neutral","fear","surprise","pain"] {
            guard let index = Engine.emotions.firstIndex(of:emotion) else { throw StudioError("Missing expression.") }
            project["emotion"] = Double(index)
            let session = try Engine.Session(project)
            for frame in [58,59] {
                try autoreleasepool {
                    let time = Double(frame)/60/session.duration
                    let name = "\(emotion)-\(frame)"
                    let before = try check.render(session.preview(rig:rig,time:time).mesh,name+"-source",save:true)
                    let after = try check.render(session.preview(rig:rig,time:time,fit:option).mesh,name+"-fitted",save:true)
                    let wide = emotion == "fear" || emotion == "surprise"
                    guard after.left == 0, after.right == 0,
                          wide ? (before.left > 250 && before.right > 250) : before.pixels == after.pixels else {
                        throw StudioError("Unexpected lid visibility for \(name).")
                    }
                }
            }
        }
        for side in 0...1 {
            for (up,out) in [(Float(0),Float(0)),(1,0),(0,1),(1,1)] {
                try autoreleasepool {
                    var p = Pose()
                    p.pair(.eyeWideLeft,1)
                    p.values[8+side] = 1
                    p.values[16+side] = up
                    p.values[14+side] = out
                    let name = "wink-\(side)-\(Int(up))-\(Int(out))"
                    let before = try check.render(rig.mesh(p),name+"-source")
                    let row = calibration.fit(p.values,using:option)
                    let after = try check.render(rig.mesh(Pose(values:row)),name+"-fitted")
                    guard side == 0
                        ? (after.left == 0 && before.right == after.right && after.right > 1000)
                        : (after.right == 0 && before.left == after.left && after.left > 1000) else {
                        throw StudioError("Unexpected wink visibility for \(name).")
                    }
                }
            }
        }
        print("S-11 speech blinks and independent winks passed the Metal visibility check.")
    }
}
