// ============================================================================
// Raycast Engine - Pipelined Ray-Triangle Intersection
// Fixed-Point Q16.16, Möller-Trumbore Algorithm
// ============================================================================
`ifndef RAYCAST_ENGINE_SV
`define RAYCAST_ENGINE_SV

`include "triangle_ops.sv"

module raycast_engine #(
    parameter int MAX_TRIANGLES = 512,
    parameter int PIPELINE_STAGES = 5
)(
    input  logic        clk,
    input  logic        rst_n,

    // Triangle memory interface
    input  logic                        tri_wr_en,
    input  logic [$clog2(MAX_TRIANGLES)-1:0] tri_wr_addr,
    input  vector3_t                    tri_v0_wr,
    input  vector3_t                    tri_v1_wr,
    input  vector3_t                    tri_v2_wr,

    // Ray input
    input  logic        ray_valid,
    input  ray_t        ray_in,
    input  int          ray_max_t,       // Max distance (fixed-point)

    // Results
    output logic        ray_hit,
    output int          ray_t_out,
    output int          ray_tri_id_out,
    output vector3_t    ray_hit_point,
    output logic        ray_done,

    // Control
    input  logic [$clog2(MAX_TRIANGLES):0] num_triangles,
    input  logic        start_batch,     // Start batch raycast
    output logic        batch_busy,
    output logic        batch_done,
    output int          batch_hit_count
);

    import fixed_point_math::*;
    import vector3_ops::*;
    import triangle_ops::*;

    // -------------------------------------------------------------------------
    // Triangle vertex memories
    // -------------------------------------------------------------------------
    vector3_t tri_v0_mem [MAX_TRIANGLES];
    vector3_t tri_v1_mem [MAX_TRIANGLES];
    vector3_t tri_v2_mem [MAX_TRIANGLES];

    // -------------------------------------------------------------------------
    // State machine
    // -------------------------------------------------------------------------
    typedef enum logic [3:0] {
        ST_IDLE,
        ST_LOAD_RAY,
        ST_ITERATE,
        ST_STAGE1_READ,
        ST_STAGE2_EDGES,
        ST_STAGE3_CROSS,
        ST_STAGE4_BARYCENTRIC,
        ST_STAGE5_HIT_TEST,
        ST_UPDATE_BEST,
        ST_DONE
    } state_t;

    state_t state;

    // -------------------------------------------------------------------------
    // Counters and tracking
    // -------------------------------------------------------------------------
    logic [$clog2(MAX_TRIANGLES):0] tri_counter;
    logic [$clog2(MAX_TRIANGLES):0] hit_counter;

    // Current ray
    ray_t current_ray;
    int   current_max_t;

    // Best hit tracking
    int   best_t;
    int   best_tri_id;
    vector3_t best_hit_point;

    // -------------------------------------------------------------------------
    // Pipeline registers (5-stage)
    // -------------------------------------------------------------------------
    // Stage 1: Read triangle vertices
    vector3_t s1_v0, s1_v1, s1_v2;
    logic     s1_valid;
    int       s1_tri_id;

    // Stage 2: Compute edges
    vector3_t s2_edge1, s2_edge2;
    vector3_t s2_v0;
    logic     s2_valid;
    int       s2_tri_id;

    // Stage 3: Cross product (h = ray_dir x edge2)
    vector3_t s3_h;
    int       s3_a;
    vector3_t s3_edge1;
    vector3_t s3_v0;
    logic     s3_valid;
    int       s3_tri_id;

    // Stage 4: Barycentric u, f, s, q
    int       s4_f;
    int       s4_u;
    vector3_t s4_s;
    vector3_t s4_q;
    logic     s4_valid;
    int       s4_tri_id;
    vector3_t s4_v0;

    // Stage 5: Final hit test (v, t)
    int       s5_v;
    int       s5_t;
    logic     s5_hit;
    logic     s5_valid;
    int       s5_tri_id;
    vector3_t s5_v0;

    // -------------------------------------------------------------------------
    // Main FSM
    // -------------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= ST_IDLE;
            batch_busy <= 0;
            batch_done <= 0;
            ray_done <= 0;
            tri_counter <= 0;
            hit_counter <= 0;
            best_t <= 32'h7FFFFFFF;
            best_tri_id <= -1;
        end else begin
            case (state)
                ST_IDLE: begin
                    ray_done <= 0;
                    batch_done <= 0;
                    if (ray_valid || start_batch) begin
                        state <= ST_LOAD_RAY;
                        batch_busy <= 1;
                        tri_counter <= 0;
                        hit_counter <= 0;
                        best_t <= ray_max_t;
                        best_tri_id <= -1;
                    end
                end

                ST_LOAD_RAY: begin
                    current_ray <= ray_in;
                    current_max_t <= ray_max_t;
                    state <= ST_ITERATE;
                end

                ST_ITERATE: begin
                    if (tri_counter < num_triangles) begin
                        // Start pipeline for this triangle
                        s1_v0 <= tri_v0_mem[tri_counter];
                        s1_v1 <= tri_v1_mem[tri_counter];
                        s1_v2 <= tri_v2_mem[tri_counter];
                        s1_valid <= 1;
                        s1_tri_id <= tri_counter;
                        tri_counter <= tri_counter + 1;
                        state <= ST_STAGE1_READ;
                    end else begin
                        state <= ST_DONE;
                    end
                end

                ST_STAGE1_READ: begin
                    // Pipeline stage 1: Read vertices (already done in ST_ITERATE)
                    // Advance to stage 2
                    s2_edge1 <= v3_sub(s1_v1, s1_v0);
                    s2_edge2 <= v3_sub(s1_v2, s1_v0);
                    s2_v0 <= s1_v0;
                    s2_valid <= s1_valid;
                    s2_tri_id <= s1_tri_id;

                    // Start next triangle if available
                    if (tri_counter < num_triangles) begin
                        s1_v0 <= tri_v0_mem[tri_counter];
                        s1_v1 <= tri_v1_mem[tri_counter];
                        s1_v2 <= tri_v2_mem[tri_counter];
                        s1_valid <= 1;
                        s1_tri_id <= tri_counter;
                        tri_counter <= tri_counter + 1;
                    end else begin
                        s1_valid <= 0;
                    end
                    state <= ST_STAGE2_EDGES;
                end

                ST_STAGE2_EDGES: begin
                    // Stage 2: Compute h = ray_dir x edge2
                    s3_h <= v3_cross(current_ray.direction, s2_edge2);
                    s3_edge1 <= s2_edge1;
                    s3_v0 <= s2_v0;
                    s3_valid <= s2_valid;
                    s3_tri_id <= s2_tri_id;

                    // Advance previous stages
                    if (s1_valid) begin
                        s2_edge1 <= v3_sub(s1_v1, s1_v0);
                        s2_edge2 <= v3_sub(s1_v2, s1_v0);
                        s2_v0 <= s1_v0;
                        s2_valid <= s1_valid;
                        s2_tri_id <= s1_tri_id;
                    end else begin
                        s2_valid <= 0;
                    end

                    if (tri_counter < num_triangles) begin
                        s1_v0 <= tri_v0_mem[tri_counter];
                        s1_v1 <= tri_v1_mem[tri_counter];
                        s1_v2 <= tri_v2_mem[tri_counter];
                        s1_valid <= 1;
                        s1_tri_id <= tri_counter;
                        tri_counter <= tri_counter + 1;
                    end else begin
                        s1_valid <= 0;
                    end
                    state <= ST_STAGE3_CROSS;
                end

                ST_STAGE3_CROSS: begin
                    // Stage 3: Compute a = edge1 . h
                    s3_a <= v3_dot(s3_edge1, s3_h);

                    // Compute s = ray_origin - v0
                    s4_s <= v3_sub(current_ray.origin, s3_v0);
                    s4_valid <= s3_valid;
                    s4_tri_id <= s3_tri_id;
                    s4_v0 <= s3_v0;

                    // Advance previous stages
                    if (s2_valid) begin
                        s3_h <= v3_cross(current_ray.direction, s2_edge2);
                        s3_edge1 <= s2_edge1;
                        s3_v0 <= s2_v0;
                        s3_valid <= s2_valid;
                        s3_tri_id <= s2_tri_id;
                    end else begin
                        s3_valid <= 0;
                    end

                    if (s1_valid) begin
                        s2_edge1 <= v3_sub(s1_v1, s1_v0);
                        s2_edge2 <= v3_sub(s1_v2, s1_v0);
                        s2_v0 <= s1_v0;
                        s2_valid <= s1_valid;
                        s2_tri_id <= s1_tri_id;
                    end else begin
                        s2_valid <= 0;
                    end

                    if (tri_counter < num_triangles) begin
                        s1_v0 <= tri_v0_mem[tri_counter];
                        s1_v1 <= tri_v1_mem[tri_counter];
                        s1_v2 <= tri_v2_mem[tri_counter];
                        s1_valid <= 1;
                        s1_tri_id <= tri_counter;
                        tri_counter <= tri_counter + 1;
                    end else begin
                        s1_valid <= 0;
                    end
                    state <= ST_STAGE4_BARYCENTRIC;
                end

                ST_STAGE4_BARYCENTRIC: begin
                    // Stage 4: Compute f, u, q
                    int eps;
                    eps = 1 << 6;  // ~0.0015 in Q16.16

                    if (s3_a > -eps && s3_a < eps) begin
                        s4_f <= 0;  // Parallel, skip
                    end else begin
                        s4_f <= fdiv(FIXED_ONE, s3_a);
                    end

                    s4_u <= fmul(s4_f, v3_dot(s4_s, s3_h));
                    s4_q <= v3_cross(s4_s, s3_edge1);
                    s4_valid <= s3_valid;
                    s4_tri_id <= s3_tri_id;
                    s4_v0 <= s3_v0;

                    // Advance previous stages
                    if (s2_valid) begin
                        s3_a <= v3_dot(s2_edge1, s3_h);
                        s4_s <= v3_sub(current_ray.origin, s2_v0);
                        s4_valid <= s2_valid;
                        s4_tri_id <= s2_tri_id;
                        s4_v0 <= s2_v0;
                    end else begin
                        s4_valid <= 0;
                    end

                    if (s1_valid) begin
                        s2_edge1 <= v3_sub(s1_v1, s1_v0);
                        s2_edge2 <= v3_sub(s1_v2, s1_v0);
                        s2_v0 <= s1_v0;
                        s2_valid <= s1_valid;
                        s2_tri_id <= s1_tri_id;
                    end else begin
                        s2_valid <= 0;
                    end

                    if (tri_counter < num_triangles) begin
                        s1_v0 <= tri_v0_mem[tri_counter];
                        s1_v1 <= tri_v1_mem[tri_counter];
                        s1_v2 <= tri_v2_mem[tri_counter];
                        s1_valid <= 1;
                        s1_tri_id <= tri_counter;
                        tri_counter <= tri_counter + 1;
                    end else begin
                        s1_valid <= 0;
                    end
                    state <= ST_STAGE5_HIT_TEST;
                end

                ST_STAGE5_HIT_TEST: begin
                    int v_val, t_val;
                    int eps;
                    eps = 1 << 6;

                    v_val = fmul(s4_f, v3_dot(current_ray.direction, s4_q));
                    t_val = fmul(s4_f, v3_dot(s4_q, s4_q));  // Simplified

                    s5_v <= v_val;
                    s5_t <= t_val;
                    s5_hit <= (s4_u >= 0 && s4_u <= FIXED_ONE) &&
                              (v_val >= 0 && s4_u + v_val <= FIXED_ONE) &&
                              (t_val > eps && t_val < best_t);
                    s5_valid <= s4_valid;
                    s5_tri_id <= s4_tri_id;
                    s5_v0 <= s4_v0;

                    // Advance previous stages
                    if (s3_valid) begin
                        s4_f <= fdiv(FIXED_ONE, s3_a);
                        s4_u <= fmul(s4_f, v3_dot(s4_s, s3_h));
                        s4_q <= v3_cross(s4_s, s3_edge1);
                        s4_valid <= s3_valid;
                        s4_tri_id <= s3_tri_id;
                        s4_v0 <= s3_v0;
                    end else begin
                        s4_valid <= 0;
                    end

                    if (s2_valid) begin
                        s3_a <= v3_dot(s2_edge1, s3_h);
                        s4_s <= v3_sub(current_ray.origin, s2_v0);
                        s3_valid <= s2_valid;
                        s3_tri_id <= s2_tri_id;
                        s3_v0 <= s2_v0;
                    end else begin
                        s3_valid <= 0;
                    end

                    if (s1_valid) begin
                        s2_edge1 <= v3_sub(s1_v1, s1_v0);
                        s2_edge2 <= v3_sub(s1_v2, s1_v0);
                        s2_v0 <= s1_v0;
                        s2_valid <= s1_valid;
                        s2_tri_id <= s1_tri_id;
                    end else begin
                        s2_valid <= 0;
                    end

                    if (tri_counter < num_triangles) begin
                        s1_v0 <= tri_v0_mem[tri_counter];
                        s1_v1 <= tri_v1_mem[tri_counter];
                        s1_v2 <= tri_v2_mem[tri_counter];
                        s1_valid <= 1;
                        s1_tri_id <= tri_counter;
                        tri_counter <= tri_counter + 1;
                    end else begin
                        s1_valid <= 0;
                    end
                    state <= ST_UPDATE_BEST;
                end

                ST_UPDATE_BEST: begin
                    if (s5_valid && s5_hit) begin
                        best_t <= s5_t;
                        best_tri_id <= s5_tri_id;
                        best_hit_point <= v3_add(current_ray.origin, v3_smul(current_ray.direction, s5_t));
                        hit_counter <= hit_counter + 1;
                    end

                    // Check if pipeline is empty
                    if (!s1_valid && !s2_valid && !s3_valid && !s4_valid && !s5_valid && tri_counter >= num_triangles) begin
                        state <= ST_DONE;
                    end else begin
                        // Continue pipeline
                        if (s5_valid) begin
                            s5_hit <= (s4_u >= 0 && s4_u <= FIXED_ONE) &&
                                      (s5_v >= 0 && s4_u + s5_v <= FIXED_ONE) &&
                                      (s5_t > (1 << 6) && s5_t < best_t);
                        end
                        state <= ST_UPDATE_BEST;
                    end
                end

                ST_DONE: begin
                    ray_hit <= (best_tri_id >= 0);
                    ray_t_out <= best_t;
                    ray_tri_id_out <= best_tri_id;
                    ray_hit_point <= best_hit_point;
                    ray_done <= 1;
                    batch_hit_count <= hit_counter;
                    batch_busy <= 0;
                    batch_done <= 1;
                    state <= ST_IDLE;
                end
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // Triangle memory write
    // -------------------------------------------------------------------------
    always_ff @(posedge clk) begin
        if (tri_wr_en) begin
            tri_v0_mem[tri_wr_addr] <= tri_v0_wr;
            tri_v1_mem[tri_wr_addr] <= tri_v1_wr;
            tri_v2_mem[tri_wr_addr] <= tri_v2_wr;
        end
    end

endmodule

`endif
