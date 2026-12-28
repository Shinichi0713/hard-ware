// ============================================================================
// Vector3 Operations Module (Fixed-Point Q16.16)
// Pipeline-ready combinational/sequential vector math for 3D analysis
// ============================================================================
`ifndef VECTOR3_OPS_SV
`define VECTOR3_OPS_SV

`include "fixed_point_math.sv"

package vector3_ops;
    import fixed_point_math::*;

    // Vector3 structure in fixed-point
    typedef struct packed {
        int x;
        int y;
        int z;
    } vector3_t;

    // Vector3 addition
    function automatic vector3_t v3_add(input vector3_t a, input vector3_t b);
        vector3_t result;
        result.x = a.x + b.x;
        result.y = a.y + b.y;
        result.z = a.z + b.z;
        return result;
    endfunction

    // Vector3 subtraction
    function automatic vector3_t v3_sub(input vector3_t a, input vector3_t b);
        vector3_t result;
        result.x = a.x - b.x;
        result.y = a.y - b.y;
        result.z = a.z - b.z;
        return result;
    endfunction

    // Vector3 scalar multiplication
    function automatic vector3_t v3_smul(input vector3_t v, input int s);
        vector3_t result;
        result.x = fmul(v.x, s);
        result.y = fmul(v.y, s);
        result.z = fmul(v.z, s);
        return result;
    endfunction

    // Vector3 scalar division
    function automatic vector3_t v3_sdiv(input vector3_t v, input int s);
        vector3_t result;
        if (s == 0) return '{0, 0, 0};
        result.x = fdiv(v.x, s);
        result.y = fdiv(v.y, s);
        result.z = fdiv(v.z, s);
        return result;
    endfunction

    // Vector3 dot product
    function automatic int v3_dot(input vector3_t a, input vector3_t b);
        int term1, term2, term3;
        term1 = fmul(a.x, b.x);
        term2 = fmul(a.y, b.y);
        term3 = fmul(a.z, b.z);
        return term1 + term2 + term3;
    endfunction

    // Vector3 cross product
    function automatic vector3_t v3_cross(input vector3_t a, input vector3_t b);
        vector3_t result;
        result.x = fmul(a.y, b.z) - fmul(a.z, b.y);
        result.y = fmul(a.z, b.x) - fmul(a.x, b.z);
        result.z = fmul(a.x, b.y) - fmul(a.y, b.x);
        return result;
    endfunction

    // Vector3 length squared
    function automatic int v3_len_sq(input vector3_t v);
        return v3_dot(v, v);
    endfunction

    // Vector3 length
    function automatic int v3_len(input vector3_t v);
        return fsqrt(v3_len_sq(v));
    endfunction

    // Vector3 normalize
    function automatic vector3_t v3_normalize(input vector3_t v);
        int len;
        vector3_t result;
        len = v3_len(v);
        if (len == 0) return '{0, 0, 0};
        result.x = fdiv(v.x, len);
        result.y = fdiv(v.y, len);
        result.z = fdiv(v.z, len);
        return result;
    endfunction

    // Vector3 distance squared
    function automatic int v3_dist_sq(input vector3_t a, input vector3_t b);
        return v3_len_sq(v3_sub(a, b));
    endfunction

    // Vector3 distance
    function automatic int v3_dist(input vector3_t a, input vector3_t b);
        return v3_len(v3_sub(a, b));
    endfunction

    // Vector3 linear interpolation
    function automatic vector3_t v3_lerp(input vector3_t a, input vector3_t b, input int t);
        vector3_t diff;
        vector3_t result;
        diff = v3_sub(b, a);
        result = v3_add(a, v3_smul(diff, t));
        return result;
    endfunction

    // Vector3 component-wise min
    function automatic vector3_t v3_min(input vector3_t a, input vector3_t b);
        vector3_t result;
        result.x = fmin(a.x, b.x);
        result.y = fmin(a.y, b.y);
        result.z = fmin(a.z, b.z);
        return result;
    endfunction

    // Vector3 component-wise max
    function automatic vector3_t v3_max(input vector3_t a, input vector3_t b);
        vector3_t result;
        result.x = fmax(a.x, b.x);
        result.y = fmax(a.y, b.y);
        result.z = fmax(a.z, b.z);
        return result;
    endfunction

    // Zero vector
    function automatic vector3_t v3_zero();
        return '{0, 0, 0};
    endfunction

    // One vector
    function automatic vector3_t v3_one();
        return '{FIXED_ONE, FIXED_ONE, FIXED_ONE};
    endfunction

endpackage

`endif
