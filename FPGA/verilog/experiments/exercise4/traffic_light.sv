module traffic_light (
    input  logic clk,
    input  logic rst_n,    // active-low reset
    output logic red,
    output logic yellow,
    output logic green
);

    typedef enum logic [1:0] {
        S_RED    = 2'b00,
        S_GREEN  = 2'b01,
        S_YELLOW = 2'b10
    } state_t;

    state_t state, next_state;
    logic [1:0] count;      // counts seconds within a state (0-2)

    // State and counter register
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_RED;
            count <= 2'd0;
        end else begin
            state <= next_state;

            // Counter: reset on state change, otherwise increment
            if (state != next_state) begin
                count <= 2'd0;
            end else begin
                count <= count + 2'd1;
            end
        end
    end

    // Next-state logic and timing control
    always_comb begin
        next_state = state;

        unique case (state)
            S_RED: begin
                // 3 seconds in RED
                if (count == 2'd2)
                    next_state = S_GREEN;
            end

            S_GREEN: begin
                // 3 seconds in GREEN
                if (count == 2'd2)
                    next_state = S_YELLOW;
            end

            S_YELLOW: begin
                // 1 second in YELLOW
                if (count == 2'd0)
                    next_state = S_RED;
            end

            default: begin
                next_state = S_RED;
            end
        endcase
    end

    // Output logic (Moore)
    always_comb begin
        red    = 1'b0;
        yellow = 1'b0;
        green  = 1'b0;

        unique case (state)
            S_RED:    red    = 1'b1;
            S_GREEN:  green  = 1'b1;
            S_YELLOW: yellow = 1'b1;
            default:  red    = 1'b1;
        endcase
    end

endmodule
