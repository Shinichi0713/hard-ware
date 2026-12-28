// ============================================================================
// Fixed-Point Math Utility (Q16.16 format)
// Signed 32-bit: 1 sign bit + 15 integer bits + 16 fractional bits
// Range: [-32768, 32767.999985]
// ============================================================================
`ifndef FIXED_POINT_MATH_SV
`define FIXED_POINT_MATH_SV

package fixed_point_math;

    // Q16.16 constants
    localparam int FRAC_BITS = 16;
    localparam int FIXED_ONE = 32'd1 << FRAC_BITS;           // 1.0 in Q16.16
    localparam int FIXED_HALF = 32'd1 << (FRAC_BITS - 1);    // 0.5 in Q16.16
    localparam int FIXED_TWO = 32'd2 << FRAC_BITS;           // 2.0 in Q16.16
    localparam int FIXED_PI = 32'd205887;                   // pi * 65536 ≈ 205887
    localparam int FIXED_TWO_PI = 32'd411774;               // 2*pi * 65536
    localparam int FIXED_E = 32'd178145;                    // e * 65536 ≈ 178145
    localparam int FIXED_SQRT2 = 32'd92681;                 // sqrt(2) * 65536
    localparam int FIXED_INV_SQRT3 = 32'd37837;             // 1/sqrt(3) * 65536

    // Convert integer to fixed-point
    function automatic int to_fixed(input int int_val);
        return int_val << FRAC_BITS;
    endfunction

    // Convert fixed-point to integer (truncate)
    function automatic int to_int(input int fixed_val);
        return fixed_val >>> FRAC_BITS;
    endfunction

    // Fixed-point multiplication with rounding
    function automatic int fmul(input int a, input int b);
        longint result;
        result = (longint'(a) * longint'(b));
        // Add rounding: 0.5 LSB
        if (result < 0)
            result = result - (longint'(1) << (FRAC_BITS - 1));
        else
            result = result + (longint'(1) << (FRAC_BITS - 1));
        return int'(result >>> FRAC_BITS);
    endfunction

    // Fixed-point division
    function automatic int fdiv(input int numerator, input int denominator);
        longint num_ext;
        if (denominator == 0) return 0;
        num_ext = longint'(numerator) <<< FRAC_BITS;
        // Add rounding
        if ((num_ext >= 0) == (denominator >= 0))
            num_ext = num_ext + (longint'(denominator) >>> 1);
        else
            num_ext = num_ext - (longint'(denominator) >>> 1);
        return int'(num_ext / denominator);
    endfunction

    // Fixed-point absolute value
    function automatic int fabs(input int a);
        return (a < 0) ? -a : a;
    endfunction

    // Fixed-point minimum
    function automatic int fmin(input int a, input int b);
        return (a < b) ? a : b;
    endfunction

    // Fixed-point maximum
    function automatic int fmax(input int a, input int b);
        return (a > b) ? a : b;
    endfunction

    // Fixed-point square root (integer bit-hack method for Q16.16)
    function automatic int fsqrt(input int a);
        int x, y;
        int i;
        if (a <= 0) return 0;
        // Initial guess using bit manipulation
        x = a;
        y = (a + FIXED_ONE) >> 1;
        // Newton-Raphson iteration: y = (y + a/y) / 2
        for (i = 0; i < 8; i = i + 1) begin
            if (y == 0) y = 1;
            x = y;
            y = (y + fdiv(a, y)) >>> 1;
            if (fabs(y - x) < 256) begin  // Convergence check (~0.004 in Q16.16)
                break;
            end
        end
        return y;
    endfunction

    // Fixed-point compare (a < b)
    function automatic bit flt(input int a, input int b);
        return a < b;
    endfunction

    // Fixed-point compare (a > b)
    function automatic bit fgt(input int a, input int b);
        return a > b;
    endfunction

    // Fixed-point compare (a == b)
    function automatic bit feq(input int a, input int b);
        return a == b;
    endfunction

endpackage

`endif
