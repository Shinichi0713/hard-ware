// -----------------------------------------------------------------------------
// bmp280_spi_reader.sv
// Simple SPI reader for BMP280 pressure registers (0xF7-0xF9).
//
// - SPI mode 0 (CPOL=0, CPHA=0)
// - Reads 3 bytes: press_msb (0xF7), press_lsb (0xF8), press_xlsb (0xF9)
// - Outputs 20-bit raw pressure: {press_msb, press_lsb, press_xlsb[7:4]}
//
// Notes:
// - BMP280 also requires configuration and calibration-compensation to obtain
//   pressure in Pa. This module handles the SPI read transaction only.
// - Add a compensation pipeline (using trimming registers) for calibrated Pa.
// -----------------------------------------------------------------------------
`timescale 1ns/1ps

module bmp280_spi_reader #(
    parameter int unsigned CLK_DIV = 16  // SPI SCLK = clk / (2*CLK_DIV)
) (
    input  logic        clk,
    input  logic        rst_n,

    // Trigger a read
    input  logic        start,          // pulse to start a read transaction
    output logic        busy,

    // SPI pins
    output logic        spi_cs_n,
    output logic        spi_sclk,
    output logic        spi_mosi,
    input  logic        spi_miso,

    // Raw pressure output
    output logic [19:0] pressure_raw,   // 20-bit uncompensated pressure
    output logic        data_valid      // pulses when pressure_raw is updated
);

    typedef enum logic [2:0] {
        ST_IDLE,
        ST_ASSERT_CS,
        ST_SHIFT,
        ST_DEASSERT_CS,
        ST_DONE
    } state_t;

    state_t state;

    // Read command: address 0xF7 with read bit set => 0xF7 | 0x80 = 0xF7 (MSB already 1)
    // Then read 3 data bytes (press msb, lsb, xlsb)
    logic [31:0] tx_shift;
    logic [31:0] rx_shift;
    logic [5:0]  bit_cnt;       // total bits: 8 (addr) + 24 (data) = 32
    logic [15:0] clk_cnt;
    logic        sclk_en;
    logic        sclk_phase;   // 0: drive/setup, 1: sample

    assign spi_mosi = tx_shift[31];

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= ST_IDLE;
            busy         <= 1'b0;
            spi_cs_n     <= 1'b1;
            spi_sclk     <= 1'b0;
            tx_shift     <= 32'h0000_0000;
            rx_shift     <= 32'h0000_0000;
            bit_cnt      <= 6'd0;
            clk_cnt      <= 16'd0;
            sclk_phase   <= 1'b0;
            pressure_raw <= 20'd0;
            data_valid   <= 1'b0;
        end else begin
            data_valid <= 1'b0;

            case (state)
                ST_IDLE: begin
                    spi_cs_n   <= 1'b1;
                    spi_sclk   <= 1'b0;
                    busy       <= 1'b0;
                    clk_cnt    <= 16'd0;
                    sclk_phase <= 1'b0;
                    if (start) begin
                        // Send 0xF7 (read press_msb..) then clock in 3 bytes
                        tx_shift <= {8'hF7, 24'h00_0000};
                        rx_shift <= 32'h0;
                        bit_cnt  <= 6'd32;
                        busy     <= 1'b1;
                        state    <= ST_ASSERT_CS;
                    end
                end

                ST_ASSERT_CS: begin
                    spi_cs_n <= 1'b0;
                    spi_sclk <= 1'b0;
                    // Small setup time (half SPI clock)
                    if (clk_cnt == CLK_DIV - 1) begin
                        clk_cnt <= 16'd0;
                        state   <= ST_SHIFT;
                    end else begin
                        clk_cnt <= clk_cnt + 1'b1;
                    end
                end

                ST_SHIFT: begin
                    if (clk_cnt == CLK_DIV - 1) begin
                        clk_cnt <= 16'd0;
                        spi_sclk <= ~spi_sclk;

                        if (spi_sclk == 1'b0) begin
                            // Rising edge: slave samples MOSI, we sample MISO on next falling edge in mode 0.
                            // For mode 0, data is captured on rising edge by master too.
                            rx_shift <= {rx_shift[30:0], spi_miso};
                        end else begin
                            // Falling edge: shift out next MOSI bit
                            tx_shift <= {tx_shift[30:0], 1'b0};
                            bit_cnt  <= bit_cnt - 1'b1;
                            if (bit_cnt == 6'd1) begin
                                state <= ST_DEASSERT_CS;
                            end
                        end
                    end else begin
                        clk_cnt <= clk_cnt + 1'b1;
                    end
                end

                ST_DEASSERT_CS: begin
                    spi_cs_n <= 1'b1;
                    spi_sclk <= 1'b0;
                    if (clk_cnt == CLK_DIV - 1) begin
                        clk_cnt <= 16'd0;
                        state   <= ST_DONE;
                    end else begin
                        clk_cnt <= clk_cnt + 1'b1;
                    end
                end

                ST_DONE: begin
                    // rx_shift[23:0] contains the 3 data bytes read after address phase
                    pressure_raw <= {rx_shift[23:16], rx_shift[15:8], rx_shift[7:4]};
                    data_valid   <= 1'b1;
                    busy         <= 1'b0;
                    state        <= ST_IDLE;
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

endmodule
