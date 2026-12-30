import Metal

/// Compiles shaders from source, so building Atmos does not need Xcode's separate Metal toolchain.
func makePipeline(device: any MTLDevice, source: String, fragment: String, pixelFormat: MTLPixelFormat, blended: Bool) throws -> any MTLRenderPipelineState {
    let header = """
    #include <metal_stdlib>
    using namespace metal;
    vertex float4 fullScreen(uint i [[vertex_id]]) {
        float2 p = float2((i << 1) & 2, i & 2);
        return float4(p * 2 - 1, 0, 1);
    }

    """
    let library = try device.makeLibrary(source: header + source, options: nil)
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = library.makeFunction(name: "fullScreen")
    descriptor.fragmentFunction = library.makeFunction(name: fragment)
    let attachment = descriptor.colorAttachments[0]!
    attachment.pixelFormat = pixelFormat
    if blended {  // premultiplied alpha
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .one
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    }
    return try device.makeRenderPipelineState(descriptor: descriptor)
}
