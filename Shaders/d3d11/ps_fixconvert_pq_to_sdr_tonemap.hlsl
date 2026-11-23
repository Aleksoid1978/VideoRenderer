// Configurable HDR to SDR tone mapping.
Texture2D tex : register(t0);
SamplerState samp : register(s0);

cbuffer PS_PARAMETERS : register(b0)
{
    float LuminanceScale;
    float param2; // the content peak in nits, 0 for Fixed
    float sdrCurve;
    float measureFlags; // bit 0: use measured peak; bit 1: VP input is HLG
};

#ifdef MEASURED
// [1].z is the peak the measurement settled on, in nits, windowed and floored
// (cs_hdr_resolve.hlsl).  It is 0 until a frame has been measured, and the file's
// metadata in param2 stands in until then.
StructuredBuffer<float4> measured : register(t1);
#endif

#include "../convert/conv_matrix.hlsl"
#include "../convert/st2084.hlsl"
#ifdef MEASURED
#include "../convert/hlg.hlsl"
#endif
#include "../convert/hdr_tone_mapping.hlsl"
#include "../convert/colorspace_gamut_conversion.hlsl"
#include "../convert/hdr_tone_mapping_spline.hlsl"
#include "../convert/sdr_tone_mapping.hlsl"

static const float4x4 fix_bt2020_matrix = mul(ycbcr2020nc_rgb, rgb_ycbcr709);

struct PS_INPUT
{
    float4 Pos : SV_POSITION;
    float2 Tex : TEXCOORD;
};

float4 main(PS_INPUT input) : SV_Target
{
    float4 color = tex.Sample(samp, input.Tex); // original pixel

    // Fix incorrect (unsupported) conversion from YCbCr BT.2020 to RGB in D3D11 VP
    color = mul(fix_bt2020_matrix, color);

    // PQ to Linear
    color = saturate(color);
#ifdef MEASURED
    [branch]
    if ((uint)measureFlags & 2) {
        color.rgb = HLGtoLinear(color.rgb) * (LuminanceScale / 10000.0f);
    } else
#endif
    {
        color = ST2084ToLinear(color, LuminanceScale);
    }

#ifdef MEASURED
    float contentNits = param2;
    // SKIV uses the frame's luminance percentile before temporal smoothing and flooring.
    const bool skiv = sdrCurve > 0.5f;
    const float peak = skiv ? measured[1].x : measured[1].z;
    if (((uint)measureFlags & 1) && peak > 0.0f)
        contentNits = skiv ? peak : clamp(peak, 10000.0f / LuminanceScale + 1.0f, 10000.0f);
    const float2 autoTone = sdrCurve > 2.5f ? measured[2].zw : float2(0.0f, 0.0f);
    if (autoTone.x > 0.0f && ((uint)measureFlags & 1) && peak > 0.0f)
        contentNits *= SkivAutoToneGain(contentNits, autoTone);
    color.rgb = ConvertHdrToSdr(color.rgb, LuminanceScale, contentNits, convert_matrix_2020_to_709, sdrCurve, autoTone);
#else
    color.rgb = ConvertHdrToSdr(color.rgb, LuminanceScale, param2, convert_matrix_2020_to_709, sdrCurve);
#endif
    color.rgb = Colorspace_Gamut_Conversion_2020_to_709(color.rgb);

    // Linear to sRGB
    color = saturate(color);
    color = pow(color, 1.0 / 2.2);

    return color;
}
