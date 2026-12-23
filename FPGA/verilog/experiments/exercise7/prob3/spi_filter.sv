module spi_sensor_filter #
(
    parameter DATA_WIDTH = 16,
    parameter SPI_CLK_DIV = 8,       // SPI baud rate divider
    parameter FILTER_TAPS  = 4,      // Number of taps for FIR moving average
    parameter SPI_MODE     = 0,      // SPI mode: 0=0,0; 1=0,1; 2=1,1; 3=1,0 (CPOL,CPHA)
    parameter POLARITY     = 1'b1,   // Active-high/polarity control
    parameter DEBUG        = 1'b0    // Enable debug outputs
)
(
    input  logic               clk,       // System clock
    input  logic               rst_n,     // Active-low asynchronous reset
    // SPI master interface signals
    input  logic               spi_cs_n,  // Chip select active-low
    input  logic               spi_clk,   // SPI serial clock
    input  logic               spi_mosi,  // Master Out Slave In
    output logic               spi_miso,  // Master In Slave Out
    // Filter/control interface
    output logic [DATA_WIDTH-1:0] filtered_data,  // Filtered sensor output
    output logic                data_valid,      // Pulse high 1 cycle when valid
    output logic                spi_idle,        // High when SPI not active
    // Debug (optional)
    `ifdef VERBOSE_DEBUG
    output logic [7:0]  shift_reg_debug,
    output logic [3:0]  bit_cnt_debug,
    output logic [15:0] adc_val_debug,
    output logic [15:0] fir_sum_debug,
    `endif
);

    //=======================================================================
    // Local parameters derived from SPI_MODE
    //=======================================================================
    localparam CPHA_0 = (SPI_MODE == 0 || SPI_MODE == 1) ? 1'b0 : 1'b1;
    localparam CPOL_0 = (SPI_MODE == 0 || SPI_MODE == 2) ? 1'b0 : 1'b1;

    //=======================================================================
    // Internal signals for SPI slave reception
    //=======================================================================
    logic [7:0] shift_reg;      // 8-bit shift register for incoming data
    logic [3:0] bit_cnt;        // Bit counter (0-7)
    logic [15:0] adc_raw;       // Raw 16-bit ADC value latched
    logic        data_ready;    // Pulse for one cycle when byte complete

    // Filter buffer (circular for moving average or FIR tap storage)
    logic [15:0] filter_buf [FILTER_TAPS-1:0];
    logic [3:0]  tap_idx;       // Current write index
    logic [15:0] fir_sum;       // Accumulator for FIR sum
    logic [15:0] filtered_val;  // Final filtered output

    //=======================================================================
    // SPI Reception State Machine
    //=======================================================================
    // The SPI shifts data in on the clock edge determined by CPHA/CPOL.
    // We sample MOSI on the appropriate edge by checking the clock state.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            shift_reg     <= 0;
            bit_cnt       <= 0;
            data_ready    <= 0;
            spi_miso      <= 1'b1; // Default driven high
            adc_raw       <= 0;
            tap_idx       <= 0;
            fir_sum       <= 0;
            `ifdef VERBOSE_DEBUG
            shift_reg_debug <= 0;
            bit_cnt_debug <= 0;
            adc_val_debug <= 0;
            fir_sum_debug <= 0;
            `endif
        end else begin
            data_ready    <= 0;       // Clear default
            fir_sum       <= 0;       // Clear accumulator

            //----------------------------------------------------------------
            // SPI serial data shifting
            //----------------------------------------------------------------
            // We sample MOSI on the active edge. For simplicity and compatibility,
            // we sample on the posedge of spi_clk when it is the active edge,
            // otherwise on negedge. The actual polarity is handled by the
            // driver setting MOSI values; here we just shift on each clock.
            //----------------------------------------------------------------
            if (!spi_cs_n) begin // Chip select active: receive data
                // Sample MOSI on the active clock edge
                // For mode 0 (CPOL=0,CPHA=0): data valid on posedge
                // For mode 1 (CPOL=0,CPHA=1): data valid on negedge
                // For mode 2 (CPOL=1,CPHA=1): data valid on negedge
                // For mode 3 (CPOL=1,CPHA=0): data valid on posedge
                // We'll use a simple approach: shift on every posedge while cs_n=0
                // and let the testbench drive MOSI accordingly.
                if (spi_clk) begin // Simplified: shift on posedge
                    shift_reg <= {shift_reg[6:0], spi_mosi};
                    bit_cnt   <= bit_cnt + 1;

                    if (bit_cnt == 7) begin // 8 bits complete
                        data_ready <= 1;
                        // Drive MISO high (or could drive back previous byte)
                        spi_miso <= POLARITY; // Simple default
                    end else begin
                        spi_miso <= 1'b1; // Float/default high between bits
                    end
                end else begin
                    // On negedge, just hold state; MOSI sampled on posedge
                    spi_miso <= 1'b1;
                end
            end else begin // Chip select idle
                bit_cnt       <= 0;
                shift_reg     <= 0;
                data_ready    <= 0;
                spi_miso      <= 1'b1; // Disable output
            end
        end
    end

    //----------------------------------------------------------------
    // Latch raw ADC value when data_ready pulses
    //----------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            adc_raw <= 0;
        end else begin
            if (data_ready) begin
                adc_raw <= {shift_reg[(DATA_WIDTH-1):8], 8'b0}; // Extend to 16-bit
            end
        end
    end

    //----------------------------------------------------------------
    // FIR Moving Average / Filter Accumulation
    //----------------------------------------------------------------
    // We store the last FILTER_TAPS samples in a circular buffer.
    // The fir_sum is computed in always_comb so it updates whenever
    // the buffer changes.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tap_idx     <= 0;
            `ifdef VERBOSE_DEBUG
            shift_reg_debug <= 0;
            bit_cnt_debug <= 0;
            adc_val_debug <= 0;
            `endif
        end else begin
            // When a new sample arrives, store it in the circular buffer
            if (data_ready) begin
                filter_buf[tap_idx] <= adc_raw;
                tap_idx <= tap_idx + 1;
                if (tap_idx == FILTER_TAPS - 1)
                    tap_idx <= 0;
            end
            `ifdef VERBOSE_DEBUG
            shift_reg_debug <= shift_reg;
            bit_cnt_debug   <= bit_cnt;
            adc_val_debug   <= adc_raw;
            `endif
        end
    end

    //----------------------------------------------------------------
    // Combinational FIR sum: add all taps
    //----------------------------------------------------------------
    always_comb begin
        int s = 0;
        for (genvar i = 0; i < FILTER_TAPS; i = i + 1) begin
            s = s + filter_buf[i];
        end
        fir_sum = s;
        filtered_val = fir_sum / FILTER_TAPS;
    end

    //----------------------------------------------------------------
    // Assign module outputs
    //----------------------------------------------------------------
    assign filtered_data = filtered_val;
    assign data_valid    = data_ready;
    assign spi_idle      = spi_cs_n; // Simple idle flag

    `ifdef VERBOSE_DEBUG
    assign shift_reg_debug = shift_reg;
    assign bit_cnt_debug   = bit_cnt;
    assign adc_val_debug   = adc_raw;
    assign fir_sum_debug = fir_sum;
    `endif

endmodule : spi_sensor_filter