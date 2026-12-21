module spi_stepper (
    input  logic        clk,          // System clock
    input  logic        rst_n,        // Active-low reset
    input  logic        spi_cs_n,     // SPI chip select (active-low)
    input  logic        spi_clk,      // SPI clock
    input  logic        spi_mosi,     // SPI Master Out Slave In
    output logic        spi_miso,     // SPI Master In Slave Out
    output logic [15:0] step_count,   // Stepper motor step count
    output logic        step_en,      // Stepper motor step enable
    output logic        dir           // Stepper motor direction (0=CCW, 1=CW)
);

// Internal signals
logic [7:0]      spi_data_in;       // Received SPI data
logic [7:0]      spi_data_out;      // Transmitted SPI data
logic            spi_xfer_start;    // SPI transfer start
logic            spi_xfer_done;     // SPI transfer done
logic [15:0]     step_counter;      // Internal step counter
logic            step_direction;    // 0=CCW, 1=CW
logic [7:0]      cmd_reg;           // Command register
logic            new_cmd;           // New command flag

// -----------------------------
// SPI Master Module
// -----------------------------
spi_master #(
    .DATA_WIDTH(8),
    .CLK_DIV(8)  // Adjust based on your clock frequency
) spi_inst (
    .clk           (clk),
    .rst_n         (rst_n),
    .spi_cs_n      (spi_cs_n),
    .spi_clk       (spi_clk),
    .spi_mosi      (spi_mosi),
    .spi_miso      (spi_miso),
    .xfer_start    (spi_xfer_start),
    .xfer_done     (spi_xfer_done),
    .tx_data       (8'h00),       // Will be driven from cmd_reg
    .rx_data       (spi_data_in),
    .tx_valid      (1'b1)        // Continuously valid for simplicity
);

// -----------------------------
// Stepper Motor Controller
// -----------------------------
always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        step_counter <= 16'h0000;
        step_direction <= 1'b0;
        step_en <= 1'b0;
        cmd_reg <= 8'h00;
    end else begin
        // Default: step enable low
        step_en <= 1'b0;

        if (spi_xfer_done) begin
            cmd_reg <= spi_data_in;
            new_cmd <= 1'b1;
        end else begin
            new_cmd <= 1'b0;
        end

        // Process command
        case (cmd_reg)
            8'h01: begin // Rotate CW
                step_direction <= 1'b1;
                if (step_counter < 16'hFFFF)
                    step_counter <= step_counter + 16'h0001;
                step_en <= 1'b1;
            end
            8'h02: begin // Rotate CCW
                step_direction <= 1'b0;
                if (step_counter > 16'h0000)
                    step_counter <= step_counter - 16'h0001;
                step_en <= 1'b1;
            end
            8'h03: begin // Set speed (lower = faster)
                // Could implement speed control here
                step_en <= 1'b1;
            end
            8'h04: begin // Stop motor
                step_en <= 1'b0;
                step_counter <= 16'h0000;
            end
            default: begin
                // No command
            end
        endcase
    end
end

// Assign outputs
assign step_count = step_counter;
assign dir        = step_direction;
assign step_en    = step_en; // Will be driven by the always block above

// Assign direction output (combinational)
assign dir = step_direction;

endmodule

// --------------------------------------------------------
// SPI Master Sub-module
// --------------------------------------------------------
module spi_master (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        spi_cs_n,
    input  logic        spi_clk,
    input  logic        spi_mosi,
    output logic        spi_miso,
    input  logic        xfer_start,
    output logic        xfer_done,
    input  logic [7:0]  tx_data,
    output logic [7:0]  rx_data,
    input  logic        tx_valid
);

    logic [3:0]      bit_cnt;         // Bit counter (4-bit for simplicity, adjust as needed)
    logic [7:0]      shift_reg;       // Shift register for data
    logic            clk_en;          // Clock enable for proper sampling
    logic            state_idle;
    logic            state_shift;
    logic            state_stop;

    // Simple clock enable generation (adjust divisor as needed for your frequency)
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            clk_en <= 1'b0;
            bit_cnt <= 4'h0;
            shift_reg <= 8'h00;
        end else begin
            clk_en <= (spi_clk && !spi_cs_n) ? 1'b1 : 1'b0;

            if (!rst_n) begin
                bit_cnt <= 4'h0;
                shift_reg <= 8'h00;
            end else if (clk_en && xfer_start) begin
                if (bit_cnt == 4'h7) begin
                    bit_cnt <= 4'h0;
                    shift_reg <= {shift_reg[6:0], spi_mosi};
                end else begin
                    bit_cnt <= bit_cnt + 4'h1;
                    shift_reg <= {shift_reg[6:0], spi_mosi};
                end
            end
        end
    end

    // State machine for SPI transfer
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state_idle <= 1'b1;
            state_shift <= 1'b0;
            state_stop <= 1'b0;
            xfer_done <= 1'b0;
            spi_miso <= 1'b1; // Default high (idle)
        end else begin
            xfer_done <= 1'b0;

            case (state_idle)
                1'b1: begin
                    if (xfer_start) begin
                        state_idle <= 1'b0;
                        state_shift <= 1'b1;
                        spi_miso <= shift_reg[7]; // Send MSB first
                    end
                end
                default: begin
                    // Shift state - handled by bit counter
                end
            endcase

            // Shift state logic
            if (state_shift && clk_en) begin
                if (bit_cnt == 4'h7) begin
                    // Transfer complete
                    state_shift <= 1'b0;
                    state_stop <= 1'b1;
                    xfer_done <= 1'b1;
                    spi_miso <= 1'b1; // High after transfer
                end else begin
                    // Continue shifting
                    spi_miso <= shift_reg[7 - bit_cnt - 1]; // Next bit to send
                end
            end else if (state_stop) begin
                // Wait for chip select to go high
                if (spi_cs_n) begin
                    state_idle <= 1'b1;
                    state_stop <= 1'b0;
                end
            end
        end
    end

    // Read data from shift register
    assign rx_data = shift_reg;

endmodule