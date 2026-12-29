// ============================================================================
// Octree Spatial Acceleration Structure Engine
// Fixed-Point Q16.16, Pipelined for Nearest Neighbor and Range Search
// ============================================================================
`ifndef OCTREE_ENGINE_SV
`define OCTREE_ENGINE_SV

`include "vector3_ops.sv"
`include "bounding_box.sv"

module octree_engine #(
    parameter int MAX_POINTS  = 1024,
    parameter int MAX_NODES   = 2048,
    parameter int MAX_DEPTH   = 8,
    parameter int MAX_LEAF_POINTS = 8
)(
    input  logic        clk,
    input  logic        rst_n,

    // Build interface
    input  logic        build_start,
    output logic        build_busy,
    output logic        build_done,

    // Point data input (during build)
    input  logic                        point_wr_en,
    input  logic [$clog2(MAX_POINTS)-1:0] point_wr_addr,
    input  vector3_t                    point_wr_data,
    input  logic [$clog2(MAX_POINTS):0]   num_points,

    // Nearest neighbor query
    input  logic        nn_query_valid,
    input  vector3_t    nn_query_point,
    output logic        nn_done,
    output vector3_t    nn_result_point,
    output int          nn_result_dist_sq,
    output logic [$clog2(MAX_POINTS)-1:0] nn_result_idx,

    // Range search query
    input  logic        range_query_valid,
    input  vector3_t    range_query_point,
    input  int          range_query_radius_sq,
    output logic        range_done,
    output logic [$clog2(MAX_POINTS):0] range_result_count,
    output logic [$clog2(MAX_POINTS)-1:0] range_result_indices [MAX_POINTS],

    // Status
    output logic [$clog2(MAX_NODES):0] octree_node_count,
    output logic [$clog2(MAX_NODES):0] octree_leaf_count,
    output logic [7:0]                 octree_max_depth
);

    import fixed_point_math::*;
    import vector3_ops::*;
    import bounding_box::*;

    // -------------------------------------------------------------------------
    // Octree node structure
    // -------------------------------------------------------------------------
    typedef struct packed {
        bbox_t      bounds;
        int         children [8];     // Child node indices (-1 = no child)
        int         point_indices [MAX_LEAF_POINTS]; // Point indices for leaf
        int         num_points;       // Number of points in leaf
        bit         is_leaf;
        logic [2:0] depth;
    } octree_node_t;

    // Node memory
    octree_node_t node_mem [MAX_NODES];

    // Point memory
    vector3_t point_mem [MAX_POINTS];

    // Temporary arrays for build
    int point_order [MAX_POINTS];

    // -------------------------------------------------------------------------
    // Build state machine
    // -------------------------------------------------------------------------
    typedef enum logic [3:0] {
        BUILD_IDLE,
        BUILD_LOAD_POINTS,
        BUILD_COMPUTE_BOUNDS,
        BUILD_INIT_ROOT,
        BUILD_SUBDIVIDE,
        BUILD_DISTRIBUTE_POINTS,
        BUILD_DONE_STATE
    } build_state_t;

    build_state_t build_state;

    // Build counters and state
    logic [$clog2(MAX_POINTS):0]   build_point_counter;
    logic [$clog2(MAX_NODES):0]   build_node_counter;
    logic [$clog2(MAX_NODES):0]   build_leaf_counter;
    logic [7:0]                     build_max_depth;

    // Subdivision stack
    typedef struct packed {
        int node_idx;
        int start_idx;
        int end_idx;
        logic [2:0] depth;
    } subdiv_entry_t;

    subdiv_entry_t subdiv_stack [MAX_DEPTH * 2];
    logic [$clog2(MAX_DEPTH * 2):0] subdiv_stack_ptr;

    // Current subdivision state
    int current_node_idx;
    int current_start;
    int current_end;
    logic [2:0] current_depth;

    // -------------------------------------------------------------------------
    // Nearest neighbor state machine
    // -------------------------------------------------------------------------
    typedef enum logic [3:0] {
        NN_IDLE,
        NN_TRAVERSE,
        NN_TEST_POINTS,
        NN_DONE_STATE
    } nn_state_t;

    nn_state_t nn_state;

    // NN stack for DFS
    int nn_stack [MAX_DEPTH * 8];
    logic [$clog2(MAX_DEPTH * 8):0] nn_stack_ptr;

    vector3_t nn_query_reg;
    int nn_best_dist_sq;
    vector3_t nn_best_point;
    logic [$clog2(MAX_POINTS)-1:0] nn_best_idx;

    int nn_current_node;
    int nn_point_test_idx;

    // Child traversal order (sorted by distance to query)
    int nn_child_order [8];
    logic [2:0] nn_child_count;
    logic [2:0] nn_child_test_idx;

    // -------------------------------------------------------------------------
    // Range search state machine
    // -------------------------------------------------------------------------
    typedef enum logic [3:0] {
        RANGE_IDLE,
        RANGE_TRAVERSE,
        RANGE_TEST_POINTS,
        RANGE_DONE_STATE
    } range_state_t;

    range_state_t range_state;

    int range_stack [MAX_DEPTH * 8];
    logic [$clog2(MAX_DEPTH * 8):0] range_stack_ptr;

    vector3_t range_query_reg;
    int range_radius_sq_reg;
    logic [$clog2(MAX_POINTS):0] range_count;
    int range_current_node;
    int range_point_test_idx;

    // -------------------------------------------------------------------------
    // Build FSM
    // -------------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            build_state <= BUILD_IDLE;
            build_busy  <= 0;
            build_done  <= 0;
            build_node_counter <= 0;
            build_leaf_counter <= 0;
            build_max_depth <= 0;
        end else begin
            case (build_state)
                BUILD_IDLE: begin
                    if (build_start) begin
                        build_state <= BUILD_LOAD_POINTS;
                        build_busy <= 1;
                        build_done <= 0;
                        build_point_counter <= 0;
                        build_node_counter <= 0;
                        build_leaf_counter <= 0;
                        build_max_depth <= 0;
                        subdiv_stack_ptr <= 0;
                    end
                end

                BUILD_LOAD_POINTS: begin
                    if (point_wr_en) begin
                        point_mem[point_wr_addr] <= point_wr_data;
                        point_order[point_wr_addr] <= point_wr_addr;
                        build_point_counter <= build_point_counter + 1;
                    end
                    if (!point_wr_en && build_point_counter >= num_points) begin
                        build_state <= BUILD_COMPUTE_BOUNDS;
                        build_point_counter <= 0;
                    end
                end

                BUILD_COMPUTE_BOUNDS: begin
                    // Compute global bounds
                    bbox_t global_bounds;
                    global_bounds = bbox_empty();
                    for (int i = 0; i < num_points; i++) begin
                        global_bounds = bbox_expand(global_bounds, point_mem[i]);
                    end
                    // Initialize root node
                    node_mem[0].bounds <= global_bounds;
                    node_mem[0].is_leaf <= 1;
                    node_mem[0].num_points <= num_points;
                    node_mem[0].depth <= 0;
                    for (int i = 0; i < MAX_LEAF_POINTS && i < num_points; i++) begin
                        node_mem[0].point_indices[i] <= i;
                    end
                    for (int c = 0; c < 8; c++) begin
                        node_mem[0].children[c] <= -1;
                    end
                    build_node_counter <= 1;
                    build_leaf_counter <= 1;
                    // Push root to stack
                    subdiv_stack[0] <= '{0, 0, num_points, 3'd0};
                    subdiv_stack_ptr <= 1;
                    build_state <= BUILD_INIT_ROOT;
                end

                BUILD_INIT_ROOT: begin
                    build_state <= BUILD_SUBDIVIDE;
                end

                BUILD_SUBDIVIDE: begin
                    if (subdiv_stack_ptr > 0) begin
                        subdiv_stack_ptr <= subdiv_stack_ptr - 1;
                        automatic subdiv_entry_t entry = subdiv_stack[subdiv_stack_ptr - 1];
                        current_node_idx <= entry.node_idx;
                        current_start <= entry.start_idx;
                        current_end <= entry.end_idx;
                        current_depth <= entry.depth;

                        // Check if leaf
                        if ((entry.end_idx - entry.start_idx) <= MAX_LEAF_POINTS || entry.depth >= MAX_DEPTH) begin
                            // Keep as leaf
                            node_mem[entry.node_idx].is_leaf <= 1;
                            node_mem[entry.node_idx].num_points <= entry.end_idx - entry.start_idx;
                            build_leaf_counter <= build_leaf_counter + 1;
                            if (entry.depth > build_max_depth)
                                build_max_depth <= entry.depth;
                        end else begin
                            // Subdivide
                            automatic vector3_t center = node_mem[entry.node_idx].bounds.center;
                            automatic int child_counts [8];
                            automatic int child_starts [8];

                            for (int c = 0; c < 8; c++) begin
                                child_counts[c] = 0;
                            end

                            // Count points per octant
                            for (int i = entry.start_idx; i < entry.end_idx; i++) begin
                                automatic vector3_t p = point_mem[point_order[i]];
                                automatic int octant = 0;
                                if (p.x >= center.x) octant |= 4;
                                if (p.y >= center.y) octant |= 2;
                                if (p.z >= center.z) octant |= 1;
                                child_counts[octant]++;
                            end

                            // Compute child start indices
                            child_starts[0] = entry.start_idx;
                            for (int c = 1; c < 8; c++) begin
                                child_starts[c] = child_starts[c-1] + child_counts[c-1];
                            end

                            // Create child nodes
                            automatic int base_idx = build_node_counter;
                            build_node_counter <= build_node_counter + 8;

                            for (int c = 0; c < 8; c++) begin
                                node_mem[entry.node_idx].children[c] <= base_idx + c;
                                node_mem[base_idx + c].is_leaf <= 1;
                                node_mem[base_idx + c].num_points <= 0;
                                node_mem[base_idx + c].depth <= entry.depth + 1;
                                for (int j = 0; j < 8; j++) begin
                                    node_mem[base_idx + c].children[j] <= -1;
                                end
                            end

                            // Compute child bounds
                            for (int c = 0; c < 8; c++) begin
                                automatic vector3_t child_min, child_max;
                                child_min.x = (c & 4) ? center.x : node_mem[entry.node_idx].bounds.min_p.x;
                                child_max.x = (c & 4) ? node_mem[entry.node_idx].bounds.max_p.x : center.x;
                                child_min.y = (c & 2) ? center.y : node_mem[entry.node_idx].bounds.min_p.y;
                                child_max.y = (c & 2) ? node_mem[entry.node_idx].bounds.max_p.y : center.y;
                                child_min.z = (c & 1) ? center.z : node_mem[entry.node_idx].bounds.min_p.z;
                                child_max.z = (c & 1) ? node_mem[entry.node_idx].bounds.max_p.z : center.z;
                                node_mem[base_idx + c].bounds <= bbox_new(child_min, child_max);
                            end

                            // Push children with points to stack (reverse order for DFS)
                            automatic int stack_pos = subdiv_stack_ptr - 1;
                            for (int c = 7; c >= 0; c--) begin
                                if (child_counts[c] > 0) begin
                                    subdiv_stack[stack_pos] <= '{base_idx + c, child_starts[c], child_starts[c] + child_counts[c], entry.depth + 1};
                                    stack_pos++;
                                end
                            end
                            subdiv_stack_ptr <= stack_pos;
                        end
                    end else begin
                        build_state <= BUILD_DONE_STATE;
                    end
                end

                BUILD_DISTRIBUTE_POINTS: begin
                    build_state <= BUILD_SUBDIVIDE;
                end

                BUILD_DONE_STATE: begin
                    build_busy <= 0;
                    build_done <= 1;
                    octree_node_count <= build_node_counter;
                    octree_leaf_count <= build_leaf_counter;
                    octree_max_depth <= build_max_depth;
                    build_state <= BUILD_IDLE;
                end
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // Nearest Neighbor FSM
    // -------------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            nn_state <= NN_IDLE;
            nn_done <= 0;
            nn_best_dist_sq <= 32'h7FFFFFFF;
        end else begin
            case (nn_state)
                NN_IDLE: begin
                    nn_done <= 0;
                    if (nn_query_valid) begin
                        nn_query_reg <= nn_query_point;
                        nn_best_dist_sq <= 32'h7FFFFFFF;
                        nn_best_point <= '{0, 0, 0};
                        nn_best_idx <= 0;
                        nn_stack[0] <= 0;
                        nn_stack_ptr <= 1;
                        nn_state <= NN_TRAVERSE;
                    end
                end

                NN_TRAVERSE: begin
                    if (nn_stack_ptr == 0) begin
                        nn_state <= NN_DONE_STATE;
                    end else begin
                        nn_stack_ptr <= nn_stack_ptr - 1;
                        nn_current_node <= nn_stack[nn_stack_ptr - 1];
                        nn_state <= NN_TEST_POINTS;
                    end
                end

                NN_TEST_POINTS: begin
                    automatic int node_idx = nn_current_node;
                    automatic int node_dist = bbox_point_dist_sq(node_mem[node_idx].bounds, nn_query_reg);

                    if (node_dist < nn_best_dist_sq) begin
                        if (node_mem[node_idx].is_leaf) begin
                            // Test all points in leaf
                            for (int i = 0; i < node_mem[node_idx].num_points && i < MAX_LEAF_POINTS; i++) begin
                                automatic int pidx = node_mem[node_idx].point_indices[i];
                                automatic int dist = v3_dist_sq(point_mem[pidx], nn_query_reg);
                                if (dist < nn_best_dist_sq) begin
                                    nn_best_dist_sq <= dist;
                                    nn_best_point <= point_mem[pidx];
                                    nn_best_idx <= pidx;
                                end
                            end
                            nn_state <= NN_TRAVERSE;
                        end else begin
                            // Push children sorted by distance
                            nn_child_count <= 0;
                            for (int c = 0; c < 8; c++) begin
                                if (node_mem[node_idx].children[c] >= 0) begin
                                    automatic int child_idx = node_mem[node_idx].children[c];
                                    automatic int child_dist = bbox_point_dist_sq(node_mem[child_idx].bounds, nn_query_reg);
                                    // Simple insertion sort into child order
                                    nn_child_order[nn_child_count] <= child_idx;
                                    nn_child_count <= nn_child_count + 1;
                                end
                            end
                            // Push children (simplified: just push all)
                            for (int c = 0; c < 8; c++) begin
                                if (node_mem[node_idx].children[c] >= 0) begin
                                    nn_stack[nn_stack_ptr] <= node_mem[node_idx].children[c];
                                    nn_stack_ptr <= nn_stack_ptr + 1;
                                end
                            end
                            nn_state <= NN_TRAVERSE;
                        end
                    end else begin
                        nn_state <= NN_TRAVERSE;
                    end
                end

                NN_DONE_STATE: begin
                    nn_result_point <= nn_best_point;
                    nn_result_dist_sq <= nn_best_dist_sq;
                    nn_result_idx <= nn_best_idx;
                    nn_done <= 1;
                    nn_state <= NN_IDLE;
                end
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // Range Search FSM
    // -------------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            range_state <= RANGE_IDLE;
            range_done <= 0;
            range_count <= 0;
        end else begin
            case (range_state)
                RANGE_IDLE: begin
                    range_done <= 0;
                    if (range_query_valid) begin
                        range_query_reg <= range_query_point;
                        range_radius_sq_reg <= range_query_radius_sq;
                        range_count <= 0;
                        range_stack[0] <= 0;
                        range_stack_ptr <= 1;
                        range_state <= RANGE_TRAVERSE;
                    end
                end

                RANGE_TRAVERSE: begin
                    if (range_stack_ptr == 0) begin
                        range_state <= RANGE_DONE_STATE;
                    end else begin
                        range_stack_ptr <= range_stack_ptr - 1;
                        range_current_node <= range_stack[range_stack_ptr - 1];
                        range_state <= RANGE_TEST_POINTS;
                    end
                end

                RANGE_TEST_POINTS: begin
                    automatic int node_idx = range_current_node;
                    automatic int node_dist = bbox_point_dist_sq(node_mem[node_idx].bounds, range_query_reg);

                    if (node_dist <= range_radius_sq_reg) begin
                        if (node_mem[node_idx].is_leaf) begin
                            for (int i = 0; i < node_mem[node_idx].num_points && i < MAX_LEAF_POINTS; i++) begin
                                automatic int pidx = node_mem[node_idx].point_indices[i];
                                automatic int dist = v3_dist_sq(point_mem[pidx], range_query_reg);
                                if (dist <= range_radius_sq_reg && range_count < MAX_POINTS) begin
                                    range_result_indices[range_count] <= pidx;
                                    range_count <= range_count + 1;
                                end
                            end
                            range_state <= RANGE_TRAVERSE;
                        end else begin
                            for (int c = 0; c < 8; c++) begin
                                if (node_mem[node_idx].children[c] >= 0) begin
                                    range_stack[range_stack_ptr] <= node_mem[node_idx].children[c];
                                    range_stack_ptr <= range_stack_ptr + 1;
                                end
                            end
                            range_state <= RANGE_TRAVERSE;
                        end
                    end else begin
                        range_state <= RANGE_TRAVERSE;
                    end
                end

                RANGE_DONE_STATE: begin
                    range_result_count <= range_count;
                    range_done <= 1;
                    range_state <= RANGE_IDLE;
                end
            endcase
        end
    end

endmodule

`endif
