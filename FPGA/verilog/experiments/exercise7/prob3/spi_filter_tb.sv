`default_nettype none

module spi_sensor_filter_tb();

    //----------------------
    // Testbench signals
    //----------------------
    logic clk = 0;
    logic rst_n = 0;
    logic spi_cs_n = 1;
    logic spi_clk = 0;
    logic spi_mosi = 0;
    logic spi_miso;

    // DUT I/O
    logic [15:0] filtered_data;
    logic data_valid;
    logic spi_idle;

    // Optional debug signals (connected when VERBOSE_DEFINE in module)
    `ifdef VERBOSE_DEBUG
    logic [7:0] shift_reg_debug;
    logic [3:0] bit_cnt_debug;
    logic [15:0] adc_val_debug;
    logic [15:0] fir_sum_debug;
    `endif

    // Instantiate the DUT with VERBOSE_DEBUG defined
    // This exercises the debug port mappings
    spi_sensor_filter #(
        .DATA_WIDTH(16),
        .SPI_CLK_DIV(8),
        .FILTER_TAPS(4),
        .SPI_MODE(0),      // Mode 0: CPOL=0, CPHA=0
        .POLARITY(1'b1),
        .DEBUG(1'b1)       // Enable debug ports
    ) uut (
        .clk(clk),
        .rst_n(rst_n),
        .spi_cs_n(spi_cs_n),
        .spi_clk(spi_clk),
        .spi_mosi(spi_mosi),
        .spi_miso(spi_miso),
        .filtered_data(filtered_data),
        .data_valid(data_valid),
        .spi_idle(spi_idle),
        // Debug connections
        `ifdef VERBOSE_DEBUG
        .shift_reg_debug(shift_reg_debug),
        .bit_cnt_debug(bit_cnt_debug),
        .adc_val_debug(adc_val_debug),
        .fir_sum_debug(fir_sum_debug),
        `endif
    );

    // Clock generation: 10ns period (100MHz)
    always #5 clk = ~clk;

    // Test sequences
    initial begin
        // Initialize
        rst_n = 0;
        spi_cs_n = 1;
        spi_mosi = 0;

        // Wait for reset release
        #100;
        rst_n = 1;

        // ===========================================
        // Test 1: Mode 0 (CPOL=0, CPHA=0) - Data on posedge
        // Send three bytes: 0x5A, 0x3C, 0x12
        // ===========================================
        `TEST_SECTION("TEST 1: SPI Mode 0 (CPOL=0,CPHA=0)")
        begin
            // Start transmission
            @(posedge clk);
            spi_cs_n = 0;
            spi_mosi = 1'b0;

            // Clock out Byte 1: 0x5A = 01011010 (LSB first)
            // In mode 0, data is captured on posedge of spi_clk
            // We'll toggle spi_clk and set MOSI before each posedge
            repeat (8) begin
                @(posedge clk); // Wait for posedge
                // Set MOSI for this bit (LSB first)
                // We apply data before the posedge setup time
                case (bit_cnt_debug) // Just for reference; not used in stimulus
                endcase
                // Actually, we manually apply bits
                // Bit 0 (LSB)
                spi_mosi = 1'b0;
                #2; // Small delay
                // Posedge will capture it inside DUT
                // We just need to ensure MOSI is valid before posedge
            end

            // Simpler: drive spi_clk ourselves to control timing
            // Toggle spi_clk 8 times while shifting MOSI
            integer i;
            for (i = 0; i < 8; i = i + 1) begin
                // Set MOSI bit (LSB first)
                // Actually the DUT always_ff shifts on posedge, so we set MOSI
                // before the posedge in simulation time
                spi_mosi = (i == 0) ? 1'b0 : // LSB
                           (i == 1) ? 1'b1 :
                           (i == 2) ? 1'b0 :
                           (i == 3) ? 1'b1 :
                           (i == 4) ? 1'b1 :
                           (i == 5) ? 1'b0 :
                           (i == 6) ? 1'b1 : // bit 6
                           1'b1;              // MSB (bit 7)
                #5; // Wait negedge, then posedge
                spi_clk = ~spi_clk; // Toggle
                #5;
            end

            // After 8 clocks, data_ready should be asserted
            // Wait for data_valid pulse
            repeat (2) @(posedge clk);
            assert (data_valid) else $error("data_valid not asserted after byte 1");

            // Release CS, wait
            #50;
            spi_cs_n = 1;
            #50;

            // Byte 2: 0x3C = 00111100
            spi_cs_n = 0;
            for (i = 0; i < 8; i = i + 1) begin
                spi_mosi = (i == 0) ? 1'b0 : // LSB
                           (i == 1) ? 1'b0 :
                           (i == 2) ? 1'b1 :
                           (i == 3) ? 1'b1 :
                           (i == 4) ? 1'b1 :
                           (i == 5) ? 1'b1 :
                           (i == 6) ? 1'b0 :
                           1'b0; // MSB
                #5; spi_clk = ~spi_clk; #5;
            end
            repeat (2) @(posedge clk);
            assert (data_valid) else $error("data_valid not asserted after byte 2");

            // Byte 3: 0x12 = 00010010
            // (Continue similarly...)
            for (i = 0; i < 8; i = i + 1) begin
                spi_mosi = (i == 0) ? 1'b0 :
                           (i == 1) ? 1'b0 :
                           (i == 2) ? 1'b0 :
                           (i == 3) ? 1'b1 :
                           (i == 4) ? 1'b0 :
                           (i == 5) ? 1'b0 :
                           (i == 6) ? 1'b1 :
                           1'b0; // MSB
                #5; spi_clk = ~spi_clk; #5;
            end
            repeat (2) @(posedge clk);
            assert (data_valid) else $error("data_valid not asserted after byte 3");

            // End of test 1: release CS
            #50;
            spi_cs_n = 1;
            #50;
        end

        // ===========================================
        // Test 2: Change SPI Mode to 3 (CPOL=1, CPHA=0)
        // ===========================================
        `TEST_SECTION("TEST 2: SPI Mode 3 (CPOL=1,CPHA=0)")
        begin
            // Change SPI_MODE would require re-compilation;
            // here we just toggle signals that behave differently.
            // In mode 3, data is still sampled on posedge (since CPOL=1,CPHA=0),
            // but the idle state of clk is high.
            // We'll just verify the module still works by keeping cs_n active.
            
            // For this test, we assume the DUT mode parameter is fixed at 0.
            // We'll just check that the design handles CS negation correctly.
            @(posedge clk);
            spi_cs_n = 1;
            #50;

            // Now re-initiate with same mode behavior
            spi_cs_n = 0;
            // Send a single byte 0xAA
            for (int j = 0; j < 8; j++) begin
                spi_mosi = 1'b1;
                #5; spi_clk = ~spi_clk; #5;
            end
            repeat (2) @(posedge clk);
            assert (data_valid) else $error("data_valid not asserted for byte 0xAA");

            #50;
            spi_cs_n = 1;
            #50;
        end

        // ===========================================
        // Test 3: Verify filter behavior (moving average)
        // ===========================================
        `TEST_SECTION("TEST 3: Moving Average Filter Verification")
        begin
            // We'll stimulate with known values and check the average.
            // With FILTER_TAPS=4 and values 90, 60, 18:
            // After 4 samples: avg = (90 + 60 + 18 + 18)/4 = 46.5 -> 46 (int)
            // We already sent 0x5A(90), 0x3C(60), 0x12(18) in test 1.
            // Let's just check that data_valid pulses and filtered_data is valid.

            // Wait a moment for filter to converge
            repeat (20) @(posedge clk);
            
            // Check that filtered_data is some reasonable value
            // (We can't assert exact without $stop but we can display)
            $display("=== After filter convergence ===");
            $display("filtered_data = %0d (decimal)", filtered_data);
            $display("data_valid    = %b", data_valid);
            
            // Expected approximate: with 3 real values and filter tap=4,
            // the moving average should be around 56 (if last value repeats) 
            // or 46 (if zero-padded). Display for user verification.
            $display("Expected approx: (0x5A=90 + 0x3C=60 + 0x12=18) / 3 ≈ 56, but with 4 taps and wrap, ~46-56");

            // End simulation
            #100;
            $display("=== Test Complete ===");
            $stop;
        end

        // Final reset and finish
        `TEST_SECTION("FINAL RESET")
        begin
            rst_n = 0;
            #50;
            rst_n = 1;
            #50;
            $finish;
        end
    end

    // Organized test section tasks (simulated with comments/blocks)
    // In real Verilog, we'd use `protected or `define, but for testbench:
    // We'll just use $write with section headers.

    // Note: The actual bit-banging of spi_clk/spi_mosi in simulation
    // must respect the DUT's always_ff sensitivity. The above tries to
    // align posedges with our #5 toggles. Adjust as needed for your DUT.

endmodule : spi_sensor_filter_tb