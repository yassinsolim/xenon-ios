import Foundation
import Metal

/// The functions of `XenosMetal.metal`.
public enum XenonShaders {
    public enum LoadError: Error { case missingSource, missingFunction(String) }

    /// Xcode compiles the shaders into the bundle. `swift build` copies the source, which Metal then compiles here.
    public static func makeLibrary(device: any MTLDevice) throws -> any MTLLibrary {
        if let library = try? device.makeDefaultLibrary(bundle: .module) {
            return library
        }
        guard let url = Bundle.module.url(forResource: "XenosMetal", withExtension: "metal") else {
            throw LoadError.missingSource
        }
        let options = MTLCompileOptions()
        options.languageVersion = .version3_0
        return try device.makeLibrary(source: String(contentsOf: url, encoding: .utf8), options: options)
    }
}
