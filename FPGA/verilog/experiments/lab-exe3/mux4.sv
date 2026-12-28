//==================================================
// 4:1 Multiplexer (parameterized, hierarchical)
// Extended from a 2:1 mux to a 4:1 mux
//==================================================
module mux4 #(
    parameter int WIDTH = 4
) (
    input  logic [WIDTH-1:0] d0,
    input  logic [WIDTH-1:0] d1,
    input  logic [WIDTH-1:0] d2,
    input  logic [WIDTH-1:0] d3,
    input  logic [1:0]       sel,
    output logic [WIDTH-1:0] y
);

    logic [WIDTH-1:0] y_low;
    logic [WIDTH-1:0] y_high;

    // First stage: select within each pair
    mux2 #(.WIDTH(WIDTH)) u_mux_low (
        .d0 (d0),
        .d1 (d1),
        .sel(sel[0]),
        .y  (y_low)
    );

    mux2 #(.WIDTH(WIDTH)) u_mux_high (
        .d0 (d2),
        .d1 (d3),
        .sel(sel[0]),
        .y  (y_high)
    );

    // Second stage: select between the two pairs
    mux2 #(.WIDTH(WIDTH)) u_mux_final (
        .d0 (y_low),
        .d1 (y_high),
        .sel(sel[1]),
        .y  (y)
    );

endmodule
