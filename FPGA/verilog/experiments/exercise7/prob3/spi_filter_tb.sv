`default_nettype none

module spi_sensor_filter_tb();

    // Testbench signals
    logic clk = 0;
    logic rst_n = 0;
    logic spi_cs_n = 1;
    logic spi_clk = 0;
    logic spi_mosi = 0;
    logic spi_miso;
    logic [15:0] filtered_data;
    logic data_valid;

    // Instantiate the DUT
    spi_sensor_filter #(
        .DATA_WIDTH(16),
        .SPI_CLK_DIV(8),
        .FILTER_TAPS(4)
    ) uut (
        .clk(clk),
        .rst_n(rst_n),
        .spi_cs_n(spi_cs_n),
        .spi_clk(spi_clk),
        .spi_mosi(spi_mosi),
        .spi_miso(spi_miso),
        .filtered_data(filtered_data),
        .data_valid(data_valid)
    );

    // Clock generation: 10ns period (100MHz)
    always #5 clk = ~clk;

    // Stimulus
    initial begin
        // Initialize inputs
        rst_n = 0;
        spi_cs_n = 1;
        spi_mosi = 0;
        spi_clk = 0;

        // Wait reset
        #100;
        rst_n = 1;

        // Test: Transmit three successive 8-byte SPI values
        // Value 1: 0x5A = 90 decimal
        // Value 2: 0x3C = 60 decimal
        // Value 3: 0x12 = 18 decimal
        // Expected moving average after 4 taps: (90 + 60 + 18 + 18) / 4 = 46.5 -> 46 (integer)
        // But with 3 values and taps=4, last value repeats: (90 + 60 + 18 + 18)/4 = 46

        // Simulate SPI master driving data onto MOSI while toggling SPI clk
        // We'll drive CS low, then clock out 3 bytes

        @(posedge clk);
        // Start SPI transmission
        spi_cs_n = 0;
        spi_mosi = 1'b0;

        // Clock out first byte: 0x5A (binary: 01011010)
        // MOSO data is sampled on rising edge of spi_clk in the DUT
        // Our shift register shifts on posedge of spi_clk when spi_clk is high
        // Actually the DUT shifts when spi_clk is HIGH (level sensitive in always_ff)
        // Let's carefully apply data on falling edge and clock rise
        // For simplicity, we'll just toggle spi_clk and set MOSI before each cycle

        // Byte 1: 0x5A
        forever begin
            // Set MOSI bit and clock pulse
            // The DUT samples on posedge of spi_clk inside always_ff
            // We need to set spi_mosi before posedge
            spi_mosi = 1'b1; // LSB first
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b0;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b1;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b1;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b0;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b1;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b0;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b1; // MSB
            #5; spi_clk = 1; #5; spi_clk = 0;
            assert (uut.data_ready) else $error("data_ready not asserted after byte 1");
            break;
        end

        // Wait a bit
        #50;

        // Byte 2: 0x3C
        forever begin
            spi_mosi = 1'b0; // LSB
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b1;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b0;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b0;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b1;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b1;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b0;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b1;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b0; // MSB
            #5; spi_clk = 1; #5; spi_clk = 0;
            assert (uut.data_ready) else $error("data_ready not asserted after byte 2");
            break;
        end

        #50;

        // Byte 3: 0x12
        forever begin
            spi_mosi = 1'b0; // LSB
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b1;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b0;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b1;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b0;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b0;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b1;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b1;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b0;
            #5; spi_clk = 1; #5; spi_clk = 0;
            spi_mosi = 1'b1; // MSB
            #5; spi_clk = 1; #5; spi_clk = 0;
            assert (uut.data_ready) else $error("data_ready not asserted after byte 3");
            break;
        end

        #50;

        // Release CS
        @(posedge clk);
        spi_cs_n = 1;

        // Wait for simulation to stabilize
        #100;

        $display("=== Simulation Complete ===");
        $display("Final filtered_data = %d (expected ~46 for moving avg of 90,60,18 with 4 taps)", filtered_data);
        $stop;
    end

endmodule : spi_sensor_filter_tb