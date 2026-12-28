//==================================================
// 2:1 Multiplexer (parameterized)
//==================================================
module mux2 #(
    parameter int WIDTH = 4
) (
    input  logic [WIDTH-1:0] d0,
    input  logic [WIDTH-1:0] d1,
    input  logic             sel,
    output logic [WIDTH-1:0] y
);

    always_comb begin
        unique case (sel)
            1'b0: y = d0;
            1'b1: y = d1;
            default: y = '0;
        endcase
    end

endmodule
