module spi_sensor_filter #
(
    parameter DATA_WIDTH = 16,
    parameter SPI_CLK_DIV = 8,   // SPI clock divider for baud rate
    parameter FILTER_TAPS = 4    // Number of taps for FIR filter
)
(
    input  logic        clk,       // System clock
    input  logic        rst_n,     // Active-low reset
    input  logic        spi_cs_n,  // SPI chip select (active low)
    input  logic        spi_clk,   // SPI clock
    input  logic        spi_mosi,  // SPI Master Out Slave In
    output logic        spi_miso,  // SPI Master In Slave Out
    output logic [DATA_WIDTH-1:0] filtered_data,  // Filtered sensor data output
    output logic        data_valid  // Data valid pulse
);

    //=======================================================================
    // Internal signals for SPI slave/ master state machine
    //=======================================================================
    logic [7:0] shift_register;    // Shift register for SPI data reception
    logic [3:0] bit_count;         // Counter for 8-bit bytes
    logic [15:0] adc_value;        // Raw ADC value from sensor
    logic [15:0] filtered_value;   // Filtered output value
    logic [15:0] filter_buf [FILTER_TAPS-1:0]; // Filter buffer for moving average
    logic [3:0] filter_idx;        // Index for filter buffer
    logic data_ready;              // Pulse indicating new SPI data received

    //=======================================================================
    // SPI Data Reception State Machine
    //=======================================================================
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            shift_register <= 0;
            bit_count <= 0;
            data_ready <= 0;
            spi_miso <= 1'b1; // Default high (floating)
        end else begin
            data_ready <= 0; // Clear by default
            if (!spi_cs_n) begin // Active: chip select low
                // Shift in MOSI data on SPI clock rising edge
                if (spi_clk) begin
                    shift_register <= {shift_register[6:0], spi_mosi};
                    bit_count <= bit_count + 1;
                    if (bit_count == 7) begin
                        data_ready <= 1; // One byte complete
                        spi_miso <= 1'b1; // Can drive back if needed
                    end
                end
            end else begin
                // Chip select high: idle, reset state
                bit_count <= 0;
                shift_register <= 0;
            end
        end
    end

    //=======================================================================
    // Register raw ADC value when data is ready
    //=======================================================================
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            adc_value <= 0;
        end else begin
            if (data_ready) begin
                adc_value <= shift_register[DATA_WIDTH-1:0]; // Take lower bits
            end
        end
    end

    //=======================================================================
    // FIR Moving Average Filter
    //=======================================================================
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            filter_idx <= 0;
            filtered_value <= 0;
            // Initialize filter buffer to zero
            for (genvar i = 0; i < FILTER_TAPS; i++) begin
                filter_buf[i] <= 0;
            end
        end else begin
            // Shift buffer and add new sample
            if (data_ready) begin
                filter_buf[filter_idx] <= adc_value;
                filter_idx <= filter_idx + 1;
                if (filter_idx == FILTER_TAPS - 1) begin
                    filter_idx <= 0; // Wrap around
                end
            end
        end
    end

    // Compute average of filter buffer
    always_comb begin
        int sum = 0;
        for (int i = 0; i < FILTER_TAPS; i++) begin
            sum = sum + filter_buf[i];
        end
        filtered_value = sum / FILTER_TAPS;
    end

    // Assign outputs
    assign filtered_data = filtered_value;
    assign data_valid = data_ready; // Pulse when new filtered data available

endmodule : spi_sensor_filter