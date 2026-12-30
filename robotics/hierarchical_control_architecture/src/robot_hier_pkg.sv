// ============================================================================
// robot_hier_pkg.sv
// 階層制御器用パッケージ + AXI-Liteレジスタ定義
// ============================================================================
`ifndef ROBOT_HIER_PKG_SV
`define ROBOT_HIER_PKG_SV

package robot_hier_pkg;
    // -------------------------------------------------------------------------
    // 固定小数点 Q16.16
    // -------------------------------------------------------------------------
    typedef logic signed [31:0] fix32_t;

    localparam int FRAC_BITS = 16;
    localparam fix32_t FIX_ONE      = 32'sd1 << FRAC_BITS;        // 1.0    = 65536
    localparam fix32_t FIX_TWO      = 32'sd2 << FRAC_BITS;        // 2.0    = 131072
    localparam fix32_t FIX_HALF     = 32'sd1 << (FRAC_BITS-1);  // 0.5    = 32768
    localparam fix32_t FIX_PI       = 32'sd205887;               // 3.14159*65536
    localparam fix32_t FIX_2PI      = 32'sd411774;               // 6.28318*65536
    localparam fix32_t FIX_HALF_PI  = 32'sd102943;               // 1.5708*65536
    localparam fix32_t FIX_RAD_PER_ENC = 32'sd161;                // ~2π/2560

    // -------------------------------------------------------------------------
    // 物理パラメータ（Q16.16）
    // -------------------------------------------------------------------------
    localparam fix32_t DEF_STRIDE_LEN = 32'sd6554;    // 0.1 m
    localparam fix32_t DEF_STRIDE_WID = 32'sd3277;    // 0.05 m
    localparam fix32_t DEF_AMP_HIP    = 32'sd6554;    // 0.1 rad
    localparam fix32_t DEF_AMP_KNEE   = 32'sd13107;   // 0.2 rad
    localparam fix32_t DEF_KNEE_BIAS  = 32'sd26214;   // 0.4 rad
    localparam fix32_t DEF_TORQUE_MAX = 32'sd655360;  // 10.0 Nm

    // リンク長（簡易IK用）[m]
    localparam fix32_t L_THIGH = 32'sd13107;  // 0.2 m
    localparam fix32_t L_CALF  = 32'sd19660;  // 0.3 m

    // -------------------------------------------------------------------------
    // PIDゲイン（Q16.16）
    // -------------------------------------------------------------------------
    localparam fix32_t DEF_KP_STANCE = 32'sd327680;  // 5.0
    localparam fix32_t DEF_KP_SWING  = 32'sd65536;   // 1.0
    localparam fix32_t DEF_KI        = 32'sd6554;     // 0.1
    localparam fix32_t DEF_KD        = 32'sd13107;    // 0.2
    localparam fix32_t DEF_INT_MAX   = 32'sd5242880;  // 80.0

    // -------------------------------------------------------------------------
    // タイミング
    // -------------------------------------------------------------------------
    localparam int CLK_HZ     = 50_000_000;
    localparam int CTRL_HZ   = 1_000;
    localparam int CLK_DIV   = CLK_HZ / CTRL_HZ;       // 50000
    localparam int PWM_HZ    = 20_000;
    localparam int PWM_PERIOD = CLK_HZ / PWM_HZ;       // 2500
    localparam int DEAD_TIME = 10;                     // 200 ns @ 50MHz
    localparam int WDOG_MAX  = 2000;                   // 2 sec @ 1kHz

    // -------------------------------------------------------------------------
    // 固定小数点算術関数
    // -------------------------------------------------------------------------
    function automatic fix32_t fx_mul(input fix32_t a, input fix32_t b);
        logic signed [63:0] t;
        t = (64'sd(a) * 64'sd(b));
        fx_mul = fix32_t'((t + 64'sd(1 << (FRAC_BITS-1))) >>> FRAC_BITS);
    endfunction

    function automatic fix32_t fx_div(input fix32_t a, input fix32_t b);
        if (b == 0) fx_div = 0;
        else begin
            logic signed [63:0] t;
            t = (64'sd(a) <<< FRAC_BITS) / 64'sd(b);
            fx_div = fix32_t'(t);
        end
    endfunction

    // 簡易平方根（ニュートン法3イテレーション、Q16.16）
    function automatic fix32_t fx_sqrt(input fix32_t a);
        fix32_t x;
        if (a <= 0) fx_sqrt = 0;
        else begin
            x = a;  // 初期値
            for (int i = 0; i < 3; i++) begin
                x = (x + fx_div(a, x)) >>> 1;
            end
            fx_sqrt = x;
        end
    endfunction

    // 絶対値
    function automatic fix32_t fx_abs(input fix32_t a);
        fx_abs = (a < 0) ? -a : a;
    endfunction

    // Clamp
    function automatic fix32_t fx_clamp(input fix32_t v, input fix32_t lo, input fix32_t hi);
        if (v > hi) fx_clamp = hi;
        else if (v < lo) fx_clamp = lo;
        else fx_clamp = v;
    endfunction

    // -------------------------------------------------------------------------
    // AXI-Lite レジスタマップ
    // -------------------------------------------------------------------------
    localparam int NUM_REGS = 32;

    typedef enum logic [6:0] {
        REG_CONTROL        = 7'h00,
        REG_TARGET_VX      = 7'h04,
        REG_TARGET_VY      = 7'h08,
        REG_TARGET_OMEGA   = 7'h0C,
        REG_STRIDE_LEN     = 7'h10,
        REG_STRIDE_WID     = 7'h14,
        REG_KP_STANCE      = 7'h18,
        REG_KP_SWING       = 7'h1C,
        REG_KI             = 7'h20,
        REG_KD             = 7'h24,
        REG_TORQUE_MAX     = 7'h28,
        REG_STATUS         = 7'h2C,
        REG_PHASE          = 7'h30,
        REG_CUR_HIP0       = 7'h34,
        REG_CUR_HIP1       = 7'h38,
        REG_CUR_HIP2       = 7'h3C,
        REG_CUR_HIP3       = 7'h40,
        REG_CUR_KNEE0      = 7'h44,
        REG_CUR_KNEE1      = 7'h48,
        REG_CUR_KNEE2      = 7'h4C,
        REG_CUR_KNEE3      = 7'h50,
        REG_FORCE_Z0       = 7'h54,
        REG_FORCE_Z1       = 7'h58,
        REG_FORCE_Z2       = 7'h5C,
        REG_FORCE_Z3       = 7'h60,
        REG_GAIT_SELECT    = 7'h64
    } reg_addr_t;

endpackage

`endif
