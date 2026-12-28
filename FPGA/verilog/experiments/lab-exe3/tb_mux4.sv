//==================================================
// Testbench for mux4 (4:1 parameterized multiplexer)
//==================================================
`timescale 1ns/1ps

module tb_mux4;

    localparam int WIDTH = 4;

    // Test signals
    logic [WIDTH-1:0] d0;
    logic [WIDTH-1:0] d1;
    logic [WIDTH-1:0] d2;
    logic [WIDTH-1:0] d3;
    logic [1:0]       sel;
    logic [WIDTH-1:0] y;

    // Expected value for self-checking
    logic [WIDTH-1:0] expected;
    int error_count;

    // DUT
    mux4 #(.WIDTH(WIDTH)) uut (
        .d0 (d0),
        .d1 (d1),
        .d2 (d2),
        .d3 (d3),
        .sel(sel),
        .y  (y)
    );

    function automatic logic [WIDTH-1:0] mux4_ref(
        input logic [WIDTH-1:0] rd0,
        input logic [WIDTH-1:0] rd1,
        input logic [WIDTH-1:0] rd2,
        input logic [WIDTH-1:0] rd3,
        input logic [1:0]       rsel
    );
        case (rsel)
            2'b00: mux4_ref = rd0;
            2'b01: mux4_ref = rd1;
            2'b10: mux4_ref = rd2;
            2'b11: mux4_ref = rd3;
            default: mux4_ref = '0;
        endcase
    endfunction

    task automatic check_result(string label);
        expected = mux4_ref(d0, d1, d2, d3, sel);
        #1;
        if (y !== expected) begin
            $display("[FAIL] %s | t=%0t sel=%b d0=%h d1=%h d2=%h d3=%h y=%h expected=%h",
                     label, $time, sel, d0, d1, d2, d3, y, expected);
            error_count++;
        end else begin
            $display("[PASS] %s | t=%0t sel=%b y=%h", label, $time, sel, y);
        end
    endtask

    initial begin
        error_count = 0;

        $display("=== MUX4 (4:1) Simulation Start ===");
        $display("Time\tSel\tD0\tD1\tD2\tD3\tY");

        // Initialize inputs
        d0 = 4'h0;
        d1 = 4'h5;
        d2 = 4'hA;
        d3 = 4'hF;
        sel = 2'b00;
        #10;
        $display("%0t\t%b\t%h\t%h\t%h\t%h\t%h", $time, sel, d0, d1, d2, d3, y);
        check_result("select d0");

        // Select each input explicitly
        sel = 2'b00; #10; $display("%0t\t%b\t%h\t%h\t%h\t%h\t%h", $time, sel, d0, d1, d2, d3, y); check_result("sel=00");
        sel = 2'b01; #10; $display("%0t\t%b\t%h\t%h\t%h\t%h\t%h", $time, sel, d0, d1, d2, d3, y); check_result("sel=01");
        sel = 2'b10; #10; $display("%0t\t%b\t%h\t%h\t%h\t%h\t%h", $time, sel, d0, d1, d2, d3, y); check_result("sel=10");
        sel = 2'b11; #10; $display("%0t\t%b\t%h\t%h\t%h\t%h\t%h", $time, sel, d0, d1, d2, d3, y); check_result("sel=11");

        // Change data while selecting different inputs
        d0 = 4'h3; d1 = 4'h7; d2 = 4'hC; d3 = 4'h9;

        sel = 2'b00; #10; $display("%0t\t%b\t%h\t%h\t%h\t%h\t%h", $time, sel, d0, d1, d2, d3, y); check_result("new data sel=00");
        sel = 2'b01; #10; $display("%0t\t%b\t%h\t%h\t%h\t%h\t%h", $time, sel, d0, d1, d2, d3, y); check_result("new data sel=01");
        sel = 2'b10; #10; $display("%0t\t%b\t%h\t%h\t%h\t%h\t%h", $time, sel, d0, d1, d2, d3, y); check_result("new data sel=10");
        sel = 2'b11; #10; $display("%0t\t%b\t%h\t%h\t%h\t%h\t%h", $time, sel, d0, d1, d2, d3, y); check_result("new data sel=11");

        // Randomized-ish sweep
        repeat (8) begin
            d0 = $urandom_range(0, 15);
            d1 = $urandom_range(0, 15);
            d2 = $urandom_range(0, 15);
            d3 = $urandom_range(0, 15);
            sel = $urandom_range(0, 3);
            #10;
            $display("%0t\t%b\t%h\t%h\t%h\t%h\t%h", $time, sel, d0, d1, d2, d3, y);
            check_result("random sweep");
        end

        $display("=== Simulation End ===");
        if (error_count == 0)
            $display("RESULT: ALL TESTS PASSED");
        else
            $display("RESULT: %0d TEST(S) FAILED", error_count);

        $finish;
    end

endmodule
