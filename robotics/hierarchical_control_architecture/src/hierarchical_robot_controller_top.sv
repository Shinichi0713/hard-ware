// ============================================================================
// hierarchical_robot_controller_top.sv
// トップレベル：四足ロボット階層制御器
//
// 上位層(mission_planner) → 中位層(gait_scheduler) → 下位層(joint_controller × 4)
// + AXI4-Liteレジスタファイル + HブリッジPWM × 8（4脚 × hip/knee）
//
// クロック: 50MHz
// 制御周期: 1kHz（50MHz / 50000）
// PWM周波数: 20kHz（50MHz / 2500）
// ============================================================================
`ifndef HIERARCHICAL_ROBOT_CONTROLLER_TOP_SV
`define HIERARCHICAL_ROBOT_CONTROLLER_TOP_SV

module hierarchical_robot_controller_top #(
    parameter int NUM_LEGS = 4
)(
    // -------------------------------------------------------------------------
    // システムクロック・リセット
    // -------------------------------------------------------------------------
    input  logic        sys_clk,          // 50MHz
    input  logic        sys_rst_n,

    // -------------------------------------------------------------------------
    // AXI4-Lite インターフェース（上位CPUからの制御・モニタリング）
    // -------------------------------------------------------------------------
    input  logic [6:0]  s_axi_awaddr,
    input  logic [2:0]  s_axi_awprot,
    input  logic        s_axi_awvalid,
    output logic        s_axi_awready,
    input  logic [31:0] s_axi_wdata,
    input  logic [3:0]  s_axi_wstrb,
    input  logic        s_axi_wvalid,
    output logic        s_axi_wready,
    output logic [1:0]  s_axi_bresp,
    output logic        s_axi_bvalid,
    input  logic        s_axi_bready,
    input  logic [6:0]  s_axi_araddr,
    input  logic [2:0]  s_axi_arprot,
    input  logic        s_axi_arvalid,
    output logic        s_axi_arready,
    output logic [31:0] s_axi_rdata,
    output logic [1:0]  s_axi_rresp,
    output logic        s_axi_rvalid,
    input  logic        s_axi_rready,

    // -------------------------------------------------------------------------
    // エンコーダフィードバック（4脚 × hip/knee）
    // Q16.16 [rad]
    // -------------------------------------------------------------------------
    input  robot_hier_pkg::fix32_t enc_hip  [NUM_LEGS],
    input  robot_hier_pkg::fix32_t enc_knee [NUM_LEGS],

    // -------------------------------------------------------------------------
    // 足先垂直力（接地判定補助）[N] Q16.16
    // -------------------------------------------------------------------------
    input  robot_hier_pkg::fix32_t force_z  [NUM_LEGS],

    // -------------------------------------------------------------------------
    // HブリッジPWM出力（4脚 × hip/knee × H/L）
    // -------------------------------------------------------------------------
    output logic        pwm_hip_h  [NUM_LEGS],
    output logic        pwm_hip_l  [NUM_LEGS],
    output logic        pwm_knee_h [NUM_LEGS],
    output logic        pwm_knee_l [NUM_LEGS],

    // -------------------------------------------------------------------------
    // ステータス出力
    // -------------------------------------------------------------------------
    output logic        o_walk_active,
    output logic        o_fault_any,
    output logic        o_wdog_expired,
    output logic [9:0]  o_phase,
    output logic        o_tick_1khz          // 1kHzパルス（デバッグ用）
);
    import robot_hier_pkg::*;

    // =====================================================================
    // 1kHzタイマー生成
    // =====================================================================
    logic [$clog2(CLK_DIV)-1:0] tick_cnt;
    logic tick_1khz;

    always_ff @(posedge sys_clk or negedge sys_rst_n) begin
        if (!sys_rst_n) begin
            tick_cnt  <= '0;
            tick_1khz <= 1'b0;
        end else begin
            if (tick_cnt == CLK_DIV - 1) begin
                tick_cnt  <= '0;
                tick_1khz <= 1'b1;
            end else begin
                tick_cnt  <= tick_cnt + 1'b1;
                tick_1khz <= 1'b0;
            end
        end
    end

    assign o_tick_1khz = tick_1khz;

    // =====================================================================
    // AXI4-Lite レジスタファイル
    // =====================================================================
    logic [31:0] reg_control;
    fix32_t reg_target_vx, reg_target_vy, reg_target_omega;
    fix32_t reg_stride_len, reg_stride_wid;
    fix32_t reg_kp_stance, reg_kp_swing;
    fix32_t reg_ki, reg_kd;
    fix32_t reg_torque_max;
    logic [2:0] reg_gait_select;
    fix32_t reg_speed_thresh;
    fix32_t reg_turn_bias;

    // ステータス入力
    logic status_fault_any;
    logic status_wdog_exp;
    fix32_t status_cur_hip  [NUM_LEGS];
    fix32_t status_cur_knee [NUM_LEGS];
    fix32_t status_force_z  [NUM_LEGS];

    axi4lite_regfile u_regfile (
        .aclk             (sys_clk),
        .aresetn          (sys_rst_n),
        .awaddr           (s_axi_awaddr),
        .awprot           (s_axi_awprot),
        .awvalid          (s_axi_awvalid),
        .awready          (s_axi_awready),
        .wdata            (s_axi_wdata),
        .wstrb            (s_axi_wstrb),
        .wvalid           (s_axi_wvalid),
        .wready           (s_axi_wready),
        .bresp            (s_axi_bresp),
        .bvalid           (s_axi_bvalid),
        .bready           (s_axi_bready),
        .araddr           (s_axi_araddr),
        .arprot           (s_axi_arprot),
        .arvalid          (s_axi_arvalid),
        .arready          (s_axi_arready),
        .rdata            (s_axi_rdata),
        .rresp            (s_axi_rresp),
        .rvalid           (s_axi_rvalid),
        .rready           (s_axi_rready),
        .reg_control      (reg_control),
        .reg_target_vx    (reg_target_vx),
        .reg_target_vy    (reg_target_vy),
        .reg_target_omega (reg_target_omega),
        .reg_stride_len   (reg_stride_len),
        .reg_stride_wid   (reg_stride_wid),
        .reg_kp_stance    (reg_kp_stance),
        .reg_kp_swing     (reg_kp_swing),
        .reg_ki           (reg_ki),
        .reg_kd           (reg_kd),
        .reg_torque_max   (reg_torque_max),
        .reg_gait_select  (reg_gait_select),
        .reg_speed_thresh (reg_speed_thresh),
        .reg_turn_bias    (reg_turn_bias),
        .status_walk_active (o_walk_active),
        .status_fault_any   (status_fault_any),
        .status_wdog_exp    (status_wdog_exp),
        .status_phase       (o_phase),
        .status_cur_hip     (status_cur_hip),
        .status_cur_knee    (status_cur_knee),
        .status_force_z     (status_force_z)
    );

    wire enable = reg_control[0];
    wire rst_pid = reg_control[1];
    wire brake_all = reg_control[2];

    // =====================================================================
    // 【上位層】ミッションプランナ
    // =====================================================================
    logic        walk_active;
    fix32_t      stride_length, stride_width, phase_inc;
    logic [2:0]  gait_state;

    mission_planner u_planner (
        .clk            (sys_clk),
        .rst_n          (sys_rst_n && !rst_pid),
        .tick_1khz      (tick_1khz),
        .enable         (enable),
        .target_vx      (reg_target_vx),
        .target_vy      (reg_target_vy),
        .target_omega   (reg_target_omega),
        .cfg_stride_len (reg_stride_len),
        .cfg_stride_wid (reg_stride_wid),
        .cfg_speed_thresh (reg_speed_thresh),
        .walk_active    (walk_active),
        .stride_length  (stride_length),
        .stride_width   (stride_width),
        .phase_inc      (phase_inc),
        .gait_state     (gait_state)
    );

    assign o_walk_active = walk_active;

    // =====================================================================
    // 【中位層】歩容スケジューラ
    // =====================================================================
    fix32_t target_hip  [NUM_LEGS];
    fix32_t target_knee [NUM_LEGS];
    logic   contact     [NUM_LEGS];
    fix32_t foot_x_dbg  [NUM_LEGS];
    fix32_t foot_z_dbg  [NUM_LEGS];

    gait_scheduler u_gait (
        .clk            (sys_clk),
        .rst_n          (sys_rst_n && !rst_pid),
        .tick_1khz      (tick_1khz),
        .walk_active    (walk_active),
        .phase_inc      (phase_inc),
        .stride_length  (stride_length),
        .stride_width   (stride_width),
        .gait_select    (reg_gait_select),
        .turn_in_place  (reg_target_omega != 0 && reg_target_vx == 0 && reg_target_vy == 0),
        .turn_bias      (reg_turn_bias),
        .target_hip     (target_hip),
        .target_knee    (target_knee),
        .contact        (contact),
        .foot_x         (foot_x_dbg),
        .foot_z         (foot_z_dbg),
        .debug_phase    (o_phase)
    );

    // =====================================================================
    // 【下位層】関節制御器 × 4脚
    // =====================================================================
    fix32_t torque_hip  [NUM_LEGS];
    fix32_t torque_knee [NUM_LEGS];
    logic signed [15:0] duty_hip  [NUM_LEGS];
    logic signed [15:0] duty_knee [NUM_LEGS];
    logic   leg_saturated [NUM_LEGS];
    logic   leg_wdog      [NUM_LEGS];

    genvar gi;
    generate
        for (gi = 0; gi < NUM_LEGS; gi++) begin : leg_inst
            joint_controller u_joint (
                .clk            (sys_clk),
                .rst_n          (sys_rst_n && !rst_pid),
                .tick_1khz      (tick_1khz),
                .contact        (contact[gi]),
                .cmd_valid      (walk_active),
                .target_hip     (target_hip[gi]),
                .target_knee    (target_knee[gi]),
                .enc_hip        (enc_hip[gi]),
                .enc_knee       (enc_knee[gi]),
                .force_z        (force_z[gi]),
                .cfg_kp_stance  (reg_kp_stance),
                .cfg_kp_swing   (reg_kp_swing),
                .cfg_ki         (reg_ki),
                .cfg_kd         (reg_kd),
                .cfg_int_max    (DEF_INT_MAX),
                .cfg_torque_max (reg_torque_max),
                .torque_hip     (torque_hip[gi]),
                .torque_knee    (torque_knee[gi]),
                .pwm_duty_hip   (duty_hip[gi]),
                .pwm_duty_knee  (duty_knee[gi]),
                .saturated      (leg_saturated[gi]),
                .watchdog_expired (leg_wdog[gi])
            );

            // Hip HブリッジPWM
            h_bridge_pwm u_pwm_hip (
                .clk     (sys_clk),
                .rst_n   (sys_rst_n),
                .enable  (walk_active),
                .brake   (brake_all),
                .duty    (duty_hip[gi]),
                .pwm_h   (pwm_hip_h[gi]),
                .pwm_l   (pwm_hip_l[gi]),
                .fault   (),
                .active  ()
            );

            // Knee HブリッジPWM
            h_bridge_pwm u_pwm_knee (
                .clk     (sys_clk),
                .rst_n   (sys_rst_n),
                .enable  (walk_active),
                .brake   (brake_all),
                .duty    (duty_knee[gi]),
                .pwm_h   (pwm_knee_h[gi]),
                .pwm_l   (pwm_knee_l[gi]),
                .fault   (),
                .active  ()
            );

            // ステータス集約
            assign status_cur_hip[gi]  = enc_hip[gi];
            assign status_cur_knee[gi] = enc_knee[gi];
            assign status_force_z[gi]  = force_z[gi];
        end
    endgenerate

    // =====================================================================
    // フェイルセーフ集約
    // =====================================================================
    assign status_fault_any = (|leg_saturated);
    assign status_wdog_exp  = (|leg_wdog);
    assign o_fault_any      = status_fault_any;
    assign o_wdog_expired   = status_wdog_exp;

endmodule
`endif
