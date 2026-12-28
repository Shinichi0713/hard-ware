module traffic_light #(
    parameter int unsigned RED_T    = 3,  // RED duration (clock cycles)
    parameter int unsigned GREEN_T  = 3,  // GREEN duration (clock cycles)
    parameter int unsigned YELLOW_T = 1,  // YELLOW duration (clock cycles)
    parameter int unsigned WALK_T   = 4   // Pedestrian walk duration (clock cycles)
) (
    input  logic clk,
    input  logic rst_n,      // active-low synchronous-style reset via async assert
    input  logic ped_req,    // pedestrian request button (level, latched internally)
    input  logic emergency,  // emergency override: force all-red
    output logic red,
    output logic yellow,
    output logic green,
    output logic ped_walk,
    output logic ped_stop
);

    typedef enum logic [2:0] {
        S_RED      = 3'b000,
        S_GREEN    = 3'b001,
        S_YELLOW   = 3'b010,
        S_PED_WALK = 3'b011,
        S_EMG      = 3'b100
    } state_t;

    state_t       state, next_state;
    logic [7:0]   count;        // elapsed cycles in current state
    logic         ped_pending;  // latched pedestrian request

    // -------------------------------------------------------------------------
    // Pedestrian request latch
    // -------------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ped_pending <= 1'b0;
        end else if (state == S_PED_WALK && count == WALK_T - 1) begin
            // Clear the request when the walk phase completes
            ped_pending <= 1'b0;
        end else if (ped_req) begin
            ped_pending <= 1'b1;
        end
    end

    // -------------------------------------------------------------------------
    // State and counter registers
    // -------------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_RED;
            count <= 8'd0;
        end else begin
            state <= next_state;

            if (state != next_state) begin
                count <= 8'd0;
            end else begin
                count <= count + 8'd1;
            end
        end
    end

    // -------------------------------------------------------------------------
    // Next-state logic
    // -------------------------------------------------------------------------
    always_comb begin
        next_state = state;

        unique case (state)
            S_RED: begin
                if (emergency) begin
                    next_state = S_EMG;
                end else if (count == RED_T - 1) begin
                    next_state = S_GREEN;
                end
            end

            S_GREEN: begin
                if (emergency) begin
                    next_state = S_EMG;
                end else if (count == GREEN_T - 1) begin
                    next_state = S_YELLOW;
                end
            end

            S_YELLOW: begin
                if (emergency) begin
                    next_state = S_EMG;
                end else if (count == YELLOW_T - 1) begin
                    if (ped_pending)
                        next_state = S_PED_WALK;
                    else
                        next_state = S_RED;
                end
            end

            S_PED_WALK: begin
                if (emergency) begin
                    next_state = S_EMG;
                end else if (count == WALK_T - 1) begin
                    next_state = S_RED;
                end
            end

            S_EMG: begin
                // Hold all-red until emergency is cleared
                if (!emergency) begin
                    next_state = S_RED;
                end
            end

            default: begin
                next_state = S_RED;
            end
        endcase
    end

    // -------------------------------------------------------------------------
    // Moore outputs
    // -------------------------------------------------------------------------
    always_comb begin
        // Safe defaults
        red      = 1'b0;
        yellow   = 1'b0;
        green    = 1'b0;
        ped_walk = 1'b0;
        ped_stop = 1'b1;

        unique case (state)
            S_RED: begin
                red      = 1'b1;
                ped_stop = 1'b1;
            end

            S_GREEN: begin
                green    = 1'b1;
                ped_stop = 1'b1;
            end

            S_YELLOW: begin
                yellow   = 1'b1;
                ped_stop = 1'b1;
            end

            S_PED_WALK: begin
                red      = 1'b1;  // cars stopped during pedestrian walk
                ped_walk = 1'b1;
                ped_stop = 1'b0;
            end

            S_EMG: begin
                red      = 1'b1;  // emergency: all-red
                ped_stop = 1'b1;
            end

            default: begin
                red      = 1'b1;
                ped_stop = 1'b1;
            end
        endcase
    end

endmodule
