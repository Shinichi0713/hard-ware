// cordic.sv
// 反復CORDIC (ベクトルモード / 回転モード)
// 角度内部表現: 32768 = 180deg (Q15 angle, 1LSB = 180/32768 deg)
//
// vectoring mode: (x_in,y_in,0) -> angle = atan2(y_in,x_in), magnitude = K*sqrt(x^2+y^2)
// rotation  mode: (x_in,y_in,z_in) -> rotate vector by z_in
//
// 反復回数は ITER_WIDTH で指定 (最大16推奨)
module cordic #(
    parameter int ITER = 16
) (
    input  logic               clk,
    input  logic               rst_n,
    input  logic               start,
    input  logic               mode,      // 0: vectoring (atan2), 1: rotation (sin/cos)
    input  logic signed [31:0] x_in,
    input  logic signed [31:0] y_in,
    input  logic signed [31:0] z_in,      // rotation時の角度入力
    output logic signed [31:0] x_out,
    output logic signed [31:0] y_out,
    output logic signed [31:0] z_out,     // vectoring時の角度出力
    output logic               busy,
    output logic               done
);

    // atan(2^-i) * 32768/pi, i=0..15
    function automatic logic signed [31:0] atan_lut(input int i);
        case (i)
            0:  atan_lut = 32'sd8192;  // 45.000 deg
            1:  atan_lut = 32'sd4836;  // 26.565 deg
            2:  atan_lut = 32'sd2555;  // 14.036 deg
            3:  atan_lut = 32'sd1297;  // 7.125  deg
            4:  atan_lut = 32'sd651;   // 3.576  deg
            5:  atan_lut = 32'sd326;   // 1.790  deg
            6:  atan_lut = 32'sd163;   // 0.895  deg
            7:  atan_lut = 32'sd81;    // 0.448  deg
            8:  atan_lut = 32'sd41;    // 0.224  deg
            9:  atan_lut = 32'sd20;    // 0.112  deg
            10: atan_lut = 32'sd10;    // 0.056  deg
            11: atan_lut = 32'sd5;     // 0.028  deg
            12: atan_lut = 32'sd3;     // 0.014  deg
            13: atan_lut = 32'sd1;     // 0.007  deg
            14: atan_lut = 32'sd1;     // 0.0035 deg
            15: atan_lut = 32'sd0;
            default: atan_lut = 32'sd0;
        endcase
    endfunction

    typedef enum logic [1:0] {IDLE, RUN, FINISH} state_t;
    state_t state;

    logic signed [31:0] x;
    logic signed [31:0] y;
    logic signed [31:0] z;
    logic [4:0]         iter;
    logic               mode_r;

    // 前処理: vectoringモードでx<=0の場合は象限を補正してx>0に持ち込む
    // 角度単位: 32768 = 180deg
    logic signed [31:0] x0;
    logic signed [31:0] y0;
    logic signed [31:0] z0;

    always_comb begin
        x0 = x_in;
        y0 = y_in;
        z0 = z_in;
        if (!mode) begin
            // vectoring
            if (x_in == 0 && y_in == 0) begin
                x0 = 32'sd1;
                y0 = 32'sd0;
                z0 = 32'sd0;
            end else if (x_in > 0) begin
                x0 = x_in;
                y0 = y_in;
                z0 = 32'sd0;
            end else if (x_in < 0) begin
                if (y_in >= 0) begin
                    // Q2: atan2(y,x)= 180deg + atan2(-y,-x)  -> rotate by +180
                    x0 = -x_in;
                    y0 = -y_in;
                    z0 =  32'sd32768; // +180deg
                end else begin
                    // Q3: atan2(y,x)= -180deg + atan2(-y,-x) -> rotate by -180
                    x0 = -x_in;
                    y0 = -y_in;
                    z0 = -32'sd32768; // -180deg
                end
            end else begin
                // x_in == 0, y_in != 0
                if (y_in > 0) begin
                    x0 = 32'sd1;
                    y0 = 32'sd0;
                    z0 = 32'sd16384;  // +90deg
                end else begin
                    x0 = 32'sd1;
                    y0 = 32'sd0;
                    z0 = -32'sd16384; // -90deg
                end
            end
        end
    end

    logic signed [31:0] x_n;
    logic signed [31:0] y_n;
    logic signed [31:0] z_n;
    logic               d_positive;
    logic signed [31:0] atan_val;

    always_comb begin
        atan_val   = atan_lut(int'(iter));
        if (mode_r == 1'b0)
            d_positive = (y < 0);   // vectoring: yを0へ
        else
            d_positive = (z >= 0);  // rotation:  zを0へ

        // CORDIC基本式
        // d=+1: x=x - y>>>i, y=y + x>>>i, z=z - atan
        // d=-1: x=x + y>>>i, y=y - x>>>i, z=z + atan
        if (d_positive) begin
            x_n = x - (y >>> iter);
            y_n = y + (x >>> iter);
            z_n = z - atan_val;
        end else begin
            x_n = x + (y >>> iter);
            y_n = y - (x >>> iter);
            z_n = z + atan_val;
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state  <= IDLE;
            x      <= '0;
            y      <= '0;
            z      <= '0;
            iter   <= '0;
            mode_r <= 1'b0;
            x_out  <= '0;
            y_out  <= '0;
            z_out  <= '0;
            busy   <= 1'b0;
            done   <= 1'b0;
        end else begin
            done <= 1'b0;
            case (state)
                IDLE: begin
                    busy <= 1'b0;
                    if (start) begin
                        x      <= x0;
                        y      <= y0;
                        z      <= z0;
                        iter   <= 5'd0;
                        mode_r <= mode;
                        busy   <= 1'b1;
                        state  <= RUN;
                    end
                end

                RUN: begin
                    x <= x_n;
                    y <= y_n;
                    z <= z_n;

                    if (iter == 5'(ITER - 1)) begin
                        state <= FINISH;
                    end else begin
                        iter <= iter + 1'b1;
                    end
                end

                FINISH: begin
                    x_out <= x;
                    y_out <= y;
                    z_out <= z;
                    busy  <= 1'b0;
                    done  <= 1'b1;
                    state <= IDLE;
                end

                default: state <= IDLE;
            endcase
        end
    end

endmodule
