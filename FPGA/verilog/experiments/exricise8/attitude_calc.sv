// attitude_calc.sv
// IMU(加速度/ジャイロ) + 地磁気センサの生データから
// 機体姿勢(roll, pitch)と方位(yaw/heading)を算出する。
//
// 角度出力は centi-degree (1 = 0.01deg), 範囲はおおよそ -18000..18000
//   roll  : 右傾き正
//   pitch : 機首上げ正
//   yaw   : 北基準の方位 (磁気方位)
//
// 内部計算:
//   roll  = atan2(ay, az)
//   pitch = atan2(-ax, sqrt(ay^2 + az^2))
//   磁気ベクトルをroll/pitchで傾き補正して yaw = atan2(-my_comp, mx_comp)
module attitude_calc (
    input  logic               clk,
    input  logic               rst_n,

    input  logic signed [15:0] accel_x,
    input  logic signed [15:0] accel_y,
    input  logic signed [15:0] accel_z,
    input  logic signed [15:0] mag_x,
    input  logic signed [15:0] mag_y,
    input  logic signed [15:0] mag_z,
    input  logic               data_valid,

    output logic signed [15:0] roll_cd,    // centi-deg
    output logic signed [15:0] pitch_cd,   // centi-deg
    output logic signed [15:0] yaw_cd,     // centi-deg (heading)
    output logic               attitude_valid,
    output logic               busy
);

    // ------------------------------------------------------------
    // CORDICインスタンス (共有)
    // ------------------------------------------------------------
    logic               cordic_start;
    logic               cordic_mode;   // 0: vectoring, 1: rotation
    logic signed [31:0] cordic_x_in;
    logic signed [31:0] cordic_y_in;
    logic signed [31:0] cordic_z_in;
    logic signed [31:0] cordic_x_out;
    logic signed [31:0] cordic_y_out;
    logic signed [31:0] cordic_z_out;
    logic               cordic_busy;
    logic               cordic_done;

    cordic #(
        .ITER (16)
    ) u_cordic (
        .clk   (clk),
        .rst_n (rst_n),
        .start (cordic_start),
        .mode  (cordic_mode),
        .x_in  (cordic_x_in),
        .y_in  (cordic_y_in),
        .z_in  (cordic_z_in),
        .x_out (cordic_x_out),
        .y_out (cordic_y_out),
        .z_out (cordic_z_out),
        .busy  (cordic_busy),
        .done  (cordic_done)
    );

    // ------------------------------------------------------------
    // 内部レジスタ
    // ------------------------------------------------------------
    typedef enum logic [3:0] {
        ST_IDLE,
        ST_ROLL_START,
        ST_ROLL_WAIT,
        ST_PITCH_START,
        ST_PITCH_WAIT,
        ST_SIN_ROLL_START,
        ST_SIN_ROLL_WAIT,
        ST_SIN_PITCH_START,
        ST_SIN_PITCH_WAIT,
        ST_TILT_COMP,
        ST_YAW_START,
        ST_YAW_WAIT,
        ST_OUTPUT
    } state_t;

    state_t state;

    // 入力ラッチ
    logic signed [15:0] ax, ay, az;
    logic signed [15:0] mx, my, mz;

    // 計算結果
    logic signed [31:0] roll_ang;    // 32768 = 180deg
    logic signed [31:0] pitch_ang;
    logic signed [31:0] yaw_ang;

    logic signed [31:0] cos_r; // Q14 (16384 = 1.0)
    logic signed [31:0] sin_r;
    logic signed [31:0] cos_p;
    logic signed [31:0] sin_p;

    logic signed [31:0] mx_comp;
    logic signed [31:0] my_comp;

    // Q14スケール定数: 1/K * 16384 = 0.6072529 * 16384 = 9950
    localparam logic signed [31:0] K_INV_Q14 = 32'sd9950;
    // 1/K補正用 (CORDIC振幅K_gain=1.64676, 26981/16384)
    localparam logic signed [31:0] K_GAIN_Q14 = 32'sd26981;

    // centi-degree変換: ang * 18000 / 32768 = ang * 1125 / 2048
    function automatic logic signed [15:0] ang_to_cdeg(input logic signed [31:0] ang);
        logic signed [47:0] tmp;
        tmp = (ang * 48'sd1125) >>> 11;
        // 飽和
        if (tmp > 48'sd32767)      ang_to_cdeg = 16'sd32767;
        else if (tmp < -48'sd32768) ang_to_cdeg = -16'sd32768;
        else                        ang_to_cdeg = 16'(tmp);
    endfunction

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state          <= ST_IDLE;
            cordic_start   <= 1'b0;
            cordic_mode    <= 1'b0;
            cordic_x_in    <= '0;
            cordic_y_in    <= '0;
            cordic_z_in    <= '0;
            ax             <= '0; ay <= '0; az <= '0;
            mx             <= '0; my <= '0; mz <= '0;
            roll_ang       <= '0;
            pitch_ang      <= '0;
            yaw_ang        <= '0;
            cos_r          <= 32'sd16384;
            sin_r          <= '0;
            cos_p          <= 32'sd16384;
            sin_p          <= '0;
            mx_comp        <= '0;
            my_comp        <= '0;
            roll_cd        <= '0;
            pitch_cd       <= '0;
            yaw_cd         <= '0;
            attitude_valid <= 1'b0;
            busy           <= 1'b0;
        end else begin
            cordic_start   <= 1'b0;
            attitude_valid <= 1'b0;

            case (state)
                ST_IDLE: begin
                    busy <= 1'b0;
                    if (data_valid) begin
                        ax   <= accel_x;
                        ay   <= accel_y;
                        az   <= accel_z;
                        mx   <= mag_x;
                        my   <= mag_y;
                        mz   <= mag_z;
                        busy <= 1'b1;
                        state <= ST_ROLL_START;
                    end
                end

                // roll = atan2(ay, az)
                ST_ROLL_START: begin
                    cordic_mode  <= 1'b0; // vectoring
                    cordic_x_in  <= {{16{az[15]}}, az};
                    cordic_y_in  <= {{16{ay[15]}}, ay};
                    cordic_z_in  <= 32'sd0;
                    cordic_start <= 1'b1;
                    state        <= ST_ROLL_WAIT;
                end

                ST_ROLL_WAIT: begin
                    if (cordic_done) begin
                        roll_ang <= cordic_z_out;
                        state    <= ST_PITCH_START;
                    end
                end

                // pitch = atan2(-ax, sqrt(ay^2+az^2))
                // CORDIC vectoringで得たx_outは K_gain*sqrt(ay^2+az^2)
                // atan2(-ax, K_gain*sqrt(..)) だと誤差が出るので
                // x側を 1/K_gain 補正: x_in = cordic_x_out * 16384 / 26981 相当
                // ここでは簡易に x_in = (cordic_x_out * 9950) >>> 14 で 1/K_gain補正
                ST_PITCH_START: begin
                    cordic_mode  <= 1'b0; // vectoring
                    cordic_x_in  <= (cordic_x_out * K_INV_Q14) >>> 14; // ~= sqrt(ay^2+az^2) scaled
                    cordic_y_in  <= -{{16{ax[15]}}, ax};
                    cordic_z_in  <= 32'sd0;
                    cordic_start <= 1'b1;
                    state        <= ST_PITCH_WAIT;
                end

                ST_PITCH_WAIT: begin
                    if (cordic_done) begin
                        pitch_ang <= cordic_z_out;
                        state     <= ST_SIN_ROLL_START;
                    end
                end

                // sin/cos(roll) を rotation mode で取得
                // x0 = 9950 (1/K_gain in Q14), y0=0, z0=roll -> x=cos_q14, y=sin_q14
                ST_SIN_ROLL_START: begin
                    cordic_mode  <= 1'b1; // rotation
                    cordic_x_in  <= K_INV_Q14;
                    cordic_y_in  <= 32'sd0;
                    cordic_z_in  <= roll_ang;
                    cordic_start <= 1'b1;
                    state        <= ST_SIN_ROLL_WAIT;
                end

                ST_SIN_ROLL_WAIT: begin
                    if (cordic_done) begin
                        cos_r <= cordic_x_out;
                        sin_r <= cordic_y_out;
                        state <= ST_SIN_PITCH_START;
                    end
                end

                // sin/cos(pitch)
                ST_SIN_PITCH_START: begin
                    cordic_mode  <= 1'b1; // rotation
                    cordic_x_in  <= K_INV_Q14;
                    cordic_y_in  <= 32'sd0;
                    cordic_z_in  <= pitch_ang;
                    cordic_start <= 1'b1;
                    state        <= ST_SIN_PITCH_WAIT;
                end

                ST_SIN_PITCH_WAIT: begin
                    if (cordic_done) begin
                        cos_p <= cordic_x_out;
                        sin_p <= cordic_y_out;
                        state <= ST_TILT_COMP;
                    end
                end

                // 傾き補正 (Tilt Compensation)
                // mx_comp = mx*cos(p) + mz*sin(p)
                // my_comp = mx*sin(r)*sin(p) + my*cos(r) - mz*sin(r)*cos(p)
                ST_TILT_COMP: begin
                    mx_comp <= ($signed({{16{mx[15]}}, mx}) * cos_p
                              + $signed({{16{mz[15]}}, mz}) * sin_p) >>> 14;

                    my_comp <= ($signed({{16{mx[15]}}, mx}) * ((sin_r * sin_p) >>> 14)
                              + $signed({{16{my[15]}}, my}) * cos_r
                              - $signed({{16{mz[15]}}, mz}) * ((sin_r * cos_p) >>> 14)) >>> 14;
                    state <= ST_YAW_START;
                end

                // yaw = atan2(-my_comp, mx_comp)
                ST_YAW_START: begin
                    cordic_mode  <= 1'b0; // vectoring
                    cordic_x_in  <= mx_comp;
                    cordic_y_in  <= -my_comp;
                    cordic_z_in  <= 32'sd0;
                    cordic_start <= 1'b1;
                    state        <= ST_YAW_WAIT;
                end

                ST_YAW_WAIT: begin
                    if (cordic_done) begin
                        yaw_ang <= cordic_z_out;
                        state   <= ST_OUTPUT;
                    end
                end

                ST_OUTPUT: begin
                    roll_cd        <= ang_to_cdeg(roll_ang);
                    pitch_cd       <= ang_to_cdeg(pitch_ang);
                    yaw_cd         <= ang_to_cdeg(yaw_ang);
                    attitude_valid <= 1'b1;
                    busy           <= 1'b0;
                    state          <= ST_IDLE;
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

endmodule
