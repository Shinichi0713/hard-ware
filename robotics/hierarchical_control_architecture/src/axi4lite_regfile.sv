// ============================================================================
// axi4lite_regfile.sv
// AXI4-Lite スレーブインターフェース + 制御レジスタファイル
//
// レジスタマップ（32bit × 32レジスタ）:
//  0x00: CONTROL        [0]=enable, [1]=reset_pid, [2]=brake_all
//  0x04: TARGET_VX      Q16.16 [m/s]
//  0x08: TARGET_VY      Q16.16 [m/s]
//  0x0C: TARGET_OMEGA   Q16.16 [rad/s]
//  0x10: STRIDE_LEN     Q16.16 [m]
//  0x14: STRIDE_WID     Q16.16 [m]
//  0x18: KP_STANCE      Q16.16
//  0x1C: KP_SWING       Q16.16
//  0x20: KI             Q16.16
//  0x24: KD             Q16.16
//  0x28: TORQUE_MAX     Q16.16 [Nm]
//  0x2C: STATUS         [0]=walk_active, [1]=fault_any, [2]=wdog_exp
//  0x30: PHASE          [9:0]=current phase
//  0x34-0x40: CUR_HIP0-3  Q16.16 [rad]
//  0x44-0x50: CUR_KNEE0-3 Q16.16 [rad]
//  0x54-0x60: FORCE_Z0-3  Q16.16 [N]
//  0x64: GAIT_SELECT    [2:0]=0:trot,1:walk,2:pace,3:bound
//  0x68: SPEED_THRESH   Q16.16 [m/s]
//  0x6C: TURN_BIAS       Q16.16
//  0x70: VERSION        0x0001_0000 (v1.0)
// ============================================================================
`ifndef AXI4LITE_REGFILE_SV
`define AXI4LITE_REGFILE_SV

module axi4lite_regfile #(
    parameter int ADDR_W = 7,   // 128 bytes = 32 registers
    parameter int DATA_W = 32
)(
    // AXI4-Lite Clock & Reset
    input  logic                aclk,
    input  logic                aresetn,

    // AXI4-Lite Write Address Channel
    input  logic [ADDR_W-1:0]   awaddr,
    input  logic [2:0]          awprot,
    input  logic                awvalid,
    output logic                awready,

    // AXI4-Lite Write Data Channel
    input  logic [DATA_W-1:0]   wdata,
    input  logic [DATA_W/8-1:0] wstrb,
    input  logic                wvalid,
    output logic                wready,

    // AXI4-Lite Write Response Channel
    output logic [1:0]          bresp,
    output logic                bvalid,
    input  logic                bready,

    // AXI4-Lite Read Address Channel
    input  logic [ADDR_W-1:0]   araddr,
    input  logic [2:0]          arprot,
    input  logic                arvalid,
    output logic                arready,

    // AXI4-Lite Read Data Channel
    output logic [DATA_W-1:0]   rdata,
    output logic [1:0]          rresp,
    output logic                rvalid,
    input  logic                rready,

    // 制御レジスタ出力（上位層・中位層・下位層へ）
    output logic [31:0]         reg_control,       // [0]=enable, [1]=rst_pid, [2]=brake
    output robot_hier_pkg::fix32_t reg_target_vx,
    output robot_hier_pkg::fix32_t reg_target_vy,
    output robot_hier_pkg::fix32_t reg_target_omega,
    output robot_hier_pkg::fix32_t reg_stride_len,
    output robot_hier_pkg::fix32_t reg_stride_wid,
    output robot_hier_pkg::fix32_t reg_kp_stance,
    output robot_hier_pkg::fix32_t reg_kp_swing,
    output robot_hier_pkg::fix32_t reg_ki,
    output robot_hier_pkg::fix32_t reg_kd,
    output robot_hier_pkg::fix32_t reg_torque_max,
    output logic [2:0]          reg_gait_select,
    output robot_hier_pkg::fix32_t reg_speed_thresh,
    output robot_hier_pkg::fix32_t reg_turn_bias,

    // ステータス入力（下位層・中位層から）
    input  logic                status_walk_active,
    input  logic                status_fault_any,
    input  logic                status_wdog_exp,
    input  logic [9:0]          status_phase,
    input  robot_hier_pkg::fix32_t status_cur_hip [4],
    input  robot_hier_pkg::fix32_t status_cur_knee [4],
    input  robot_hier_pkg::fix32_t status_force_z [4]
);
    import robot_hier_pkg::*;

    localparam int NUM_REGS = 32;

    // レジスタストレージ
    logic [DATA_W-1:0] regs [NUM_REGS];

    // 書き込みアドレスデコード
    logic [4:0] wr_addr;
    logic [4:0] rd_addr;
    assign wr_addr = awaddr[6:2];
    assign rd_addr = araddr[6:2];

    // AXI書き込みFSM
    typedef enum logic [1:0] {WR_IDLE, WR_ADDR, WR_DATA, WR_RESP} wr_state_t;
    wr_state_t wr_state;

    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            wr_state <= WR_IDLE;
            awready  <= 1'b0;
            wready   <= 1'b0;
            bvalid   <= 1'b0;
            bresp    <= 2'b00;
        end else begin
            case (wr_state)
                WR_IDLE: begin
                    awready <= 1'b1;
                    wready  <= 1'b0;
                    if (awvalid && awready) begin
                        wr_state <= WR_ADDR;
                    end
                end
                WR_ADDR: begin
                    awready <= 1'b0;
                    wready  <= 1'b1;
                    if (wvalid && wready) begin
                        // バイトストローブ付き書き込み
                        for (int i = 0; i < 4; i++) begin
                            if (wstrb[i])
                                regs[wr_addr][i*8 +: 8] <= wdata[i*8 +: 8];
                        end
                        wr_state <= WR_RESP;
                    end
                end
                WR_RESP: begin
                    wready   <= 1'b0;
                    bvalid   <= 1'b1;
                    bresp    <= 2'b00;  // OKAY
                    if (bready && bvalid) begin
                        bvalid   <= 1'b0;
                        wr_state <= WR_IDLE;
                    end
                end
                default: wr_state <= WR_IDLE;
            endcase
        end
    end

    // AXI読み出しFSM
    typedef enum logic [1:0] {RD_IDLE, RD_ADDR, RD_DATA} rd_state_t;
    rd_state_t rd_state;

    always_ff @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            rd_state <= RD_IDLE;
            arready  <= 1'b0;
            rvalid   <= 1'b0;
            rresp    <= 2'b00;
            rdata    <= '0;
        end else begin
            case (rd_state)
                RD_IDLE: begin
                    arready <= 1'b1;
                    if (arvalid && arready) begin
                        arready  <= 1'b0;
                        rd_state <= RD_ADDR;
                    end
                end
                RD_ADDR: begin
                    // ステータスレジスタはリアルタイム反映
                    case (rd_addr)
                        5'h0B:  rdata <= {29'b0, status_wdog_exp, status_fault_any, status_walk_active};
                        5'h0C:  rdata <= {22'b0, status_phase};
                        5'h0D:  rdata <= fix32_t'(status_cur_hip[0]);
                        5'h0E:  rdata <= fix32_t'(status_cur_hip[1]);
                        5'h0F:  rdata <= fix32_t'(status_cur_hip[2]);
                        5'h10:  rdata <= fix32_t'(status_cur_hip[3]);
                        5'h11:  rdata <= fix32_t'(status_cur_knee[0]);
                        5'h12:  rdata <= fix32_t'(status_cur_knee[1]);
                        5'h13:  rdata <= fix32_t'(status_cur_knee[2]);
                        5'h14:  rdata <= fix32_t'(status_cur_knee[3]);
                        5'h15:  rdata <= fix32_t'(status_force_z[0]);
                        5'h16:  rdata <= fix32_t'(status_force_z[1]);
                        5'h17:  rdata <= fix32_t'(status_force_z[2]);
                        5'h18:  rdata <= fix32_t'(status_force_z[3]);
                        5'h1C:  rdata <= 32'h0001_0000;  // VERSION
                        default: rdata <= regs[rd_addr];
                    endcase
                    rvalid   <= 1'b1;
                    rresp    <= 2'b00;
                    rd_state <= RD_DATA;
                end
                RD_DATA: begin
                    if (rready && rvalid) begin
                        rvalid   <= 1'b0;
                        rd_state <= RD_IDLE;
                    end
                end
                default: rd_state <= RD_IDLE;
            endcase
        end
    end

    // デフォルト値の初期化
    initial begin
        regs[0]  = 32'h0000_0000;  // CONTROL
        regs[1]  = 32'h0000_0000;  // TARGET_VX
        regs[2]  = 32'h0000_0000;  // TARGET_VY
        regs[3]  = 32'h0000_0000;  // TARGET_OMEGA
        regs[4]  = DEF_STRIDE_LEN; // STRIDE_LEN
        regs[5]  = DEF_STRIDE_WID; // STRIDE_WID
        regs[6]  = DEF_KP_STANCE;  // KP_STANCE
        regs[7]  = DEF_KP_SWING;   // KP_SWING
        regs[8]  = DEF_KI;         // KI
        regs[9]  = DEF_KD;         // KD
        regs[10] = DEF_TORQUE_MAX; // TORQUE_MAX
        regs[11] = 32'h0000_0000;  // STATUS (RO)
        regs[12] = 32'h0000_0000;  // PHASE (RO)
        regs[13] = 32'h0000_0000;  // CUR_HIP0 (RO)
        regs[14] = 32'h0000_0000;  // CUR_HIP1 (RO)
        regs[15] = 32'h0000_0000;  // CUR_HIP2 (RO)
        regs[16] = 32'h0000_0000;  // CUR_HIP3 (RO)
        regs[17] = 32'h0000_0000;  // CUR_KNEE0 (RO)
        regs[18] = 32'h0000_0000;  // CUR_KNEE1 (RO)
        regs[19] = 32'h0000_0000;  // CUR_KNEE2 (RO)
        regs[20] = 32'h0000_0000;  // CUR_KNEE3 (RO)
        regs[21] = 32'h0000_0000;  // FORCE_Z0 (RO)
        regs[22] = 32'h0000_0000;  // FORCE_Z1 (RO)
        regs[23] = 32'h0000_0000;  // FORCE_Z2 (RO)
        regs[24] = 32'h0000_0000;  // FORCE_Z3 (RO)
        regs[25] = 32'h0000_0000;  // GAIT_SELECT
        regs[26] = FIX_ONE >>> 4;  // SPEED_THRESH = 0.0625 m/s
        regs[27] = 32'h0000_0000;  // TURN_BIAS
        regs[28] = 32'h0000_0000;
        regs[29] = 32'h0000_0000;
        regs[30] = 32'h0000_0000;
        regs[31] = 32'h0000_0000;
    end

    // レジスタ → 出力ポート
    assign reg_control      = regs[0];
    assign reg_target_vx     = fix32_t'(regs[1]);
    assign reg_target_vy     = fix32_t'(regs[2]);
    assign reg_target_omega  = fix32_t'(regs[3]);
    assign reg_stride_len    = fix32_t'(regs[4]);
    assign reg_stride_wid    = fix32_t'(regs[5]);
    assign reg_kp_stance     = fix32_t'(regs[6]);
    assign reg_kp_swing      = fix32_t'(regs[7]);
    assign reg_ki            = fix32_t'(regs[8]);
    assign reg_kd            = fix32_t'(regs[9]);
    assign reg_torque_max    = fix32_t'(regs[10]);
    assign reg_gait_select   = regs[25][2:0];
    assign reg_speed_thresh  = fix32_t'(regs[26]);
    assign reg_turn_bias     = fix32_t'(regs[27]);

endmodule
`endif
