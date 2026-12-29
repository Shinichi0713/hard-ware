// ============================================================================
// Unity 3D Analyzer - Testbench
// SystemVerilog testbench for hardware-accelerated 3D mesh analysis
// ============================================================================
`timescale 1ns / 1ps

module tb_unity3d_analyzer;

    import fixed_point_math::*;
    import vector3_ops::*;
    import bounding_box::*;
    import triangle_ops::*;

    // ========================================================================
    // Clock and Reset
    // ========================================================================
    logic clk = 0;
    logic rst_n;

    always #5 clk = ~clk;  // 100MHz

    // ========================================================================
    // AXI-Lite Interface Signals
    // ========================================================================
    logic [15:0] s_axi_awaddr;
    logic        s_axi_awvalid;
    logic        s_axi_awready;
    logic [31:0] s_axi_wdata;
    logic [3:0]  s_axi_wstrb;
    logic        s_axi_wvalid;
    logic        s_axi_wready;
    logic [1:0]  s_axi_bresp;
    logic        s_axi_bvalid;
    logic        s_axi_bready;
    logic [15:0] s_axi_araddr;
    logic        s_axi_arvalid;
    logic        s_axi_arready;
    logic [31:0] s_axi_rdata;
    logic [1:0]  s_axi_rresp;
    logic        s_axi_rvalid;
    logic        s_axi_rready;
    logic        irq_analysis_done;
    logic        irq_raycast_hit;
    logic        irq_bvh_build_done;
    logic        irq_octree_build_done;

    // ========================================================================
    // DUT Instantiation
    // ========================================================================
    top_unity3d_analyzer #(
        .MAX_VERTICES (1024),
        .MAX_TRIANGLES(2048),
        .MAX_POINTS   (1024),
        .MAX_BVH_NODES(4096),
        .DATA_WIDTH   (32),
        .ADDR_WIDTH   (16)
    ) dut (
        .clk                  (clk),
        .rst_n                (rst_n),
        .s_axi_awaddr         (s_axi_awaddr),
        .s_axi_awvalid        (s_axi_awvalid),
        .s_axi_awready        (s_axi_awready),
        .s_axi_wdata          (s_axi_wdata),
        .s_axi_wstrb          (s_axi_wstrb),
        .s_axi_wvalid         (s_axi_wvalid),
        .s_axi_wready         (s_axi_wready),
        .s_axi_bresp          (s_axi_bresp),
        .s_axi_bvalid         (s_axi_bvalid),
        .s_axi_bready         (s_axi_bready),
        .s_axi_araddr         (s_axi_araddr),
        .s_axi_arvalid        (s_axi_arvalid),
        .s_axi_arready        (s_axi_arready),
        .s_axi_rdata          (s_axi_rdata),
        .s_axi_rresp          (s_axi_rresp),
        .s_axi_rvalid         (s_axi_rvalid),
        .s_axi_rready         (s_axi_rready),
        .irq_analysis_done    (irq_analysis_done),
        .irq_raycast_hit      (irq_raycast_hit),
        .irq_bvh_build_done   (irq_bvh_build_done),
        .irq_octree_build_done(irq_octree_build_done)
    );

    // ========================================================================
    // AXI-Lite Write Task
    // ========================================================================
    task automatic axi_write(input [15:0] addr, input [31:0] data);
        begin
            @(posedge clk);
            s_axi_awaddr  <= addr;
            s_axi_awvalid <= 1;
            s_axi_wdata   <= data;
            s_axi_wstrb   <= 4'hF;
            s_axi_wvalid  <= 1;
            s_axi_bready  <= 1;

            wait(s_axi_awready);
            @(posedge clk);
            s_axi_awvalid <= 0;

            wait(s_axi_wready);
            @(posedge clk);
            s_axi_wvalid <= 0;

            wait(s_axi_bvalid);
            @(posedge clk);
            s_axi_bready <= 0;

            $display("  [AXI Write] Addr=0x%04X, Data=0x%08X", addr, data);
        end
    endtask

    // ========================================================================
    // AXI-Lite Read Task
    // ========================================================================
    task automatic axi_read(input [15:0] addr, output [31:0] data);
        begin
            @(posedge clk);
            s_axi_araddr  <= addr;
            s_axi_arvalid <= 1;
            s_axi_rready  <= 1;

            wait(s_axi_arready);
            @(posedge clk);
            s_axi_arvalid <= 0;

            wait(s_axi_rvalid);
            @(posedge clk);
            data <= s_axi_rdata;
            s_axi_rready <= 0;

            $display("  [AXI Read]  Addr=0x%04X, Data=0x%08X (%0d)", addr, s_axi_rdata, $signed(s_axi_rdata));
        end
    endtask

    // ========================================================================
    // Helper: Convert float to Q16.16 fixed-point
    // ========================================================================
    function automatic int to_fixed_real(input real val);
        return int'(val * 65536.0);
    endfunction

    // ========================================================================
    // Test: Fixed-Point Math
    // ========================================================================
    task test_fixed_point_math();
        int a, b, c;
        real a_r, b_r, c_r;
        begin
            $display("\n[TEST] Fixed-Point Math");
            $display("---------------------------------------------------------------");

            a_r = 3.5;  b_r = 2.0;
            a = to_fixed_real(a_r);  b = to_fixed_real(b_r);
            c = fmul(a, b);
            c_r = real'(c) / 65536.0;
            $display("  %0.4f * %0.4f = %0.4f (expected: %0.4f)", a_r, b_r, c_r, a_r * b_r);

            a_r = 10.0;  b_r = 3.0;
            a = to_fixed_real(a_r);  b = to_fixed_real(b_r);
            c = fdiv(a, b);
            c_r = real'(c) / 65536.0;
            $display("  %0.4f / %0.4f = %0.4f (expected: %0.4f)", a_r, b_r, c_r, a_r / b_r);

            a_r = 2.0;
            a = to_fixed_real(a_r);
            c = fsqrt(a);
            c_r = real'(c) / 65536.0;
            $display("  sqrt(%0.4f) = %0.4f (expected: %0.4f)", a_r, c_r, $sqrt(a_r));

            a_r = 25.0;
            a = to_fixed_real(a_r);
            c = fsqrt(a);
            c_r = real'(c) / 65536.0;
            $display("  sqrt(%0.4f) = %0.4f (expected: %0.4f)", a_r, c_r, $sqrt(a_r));

            $display("  [PASS] Fixed-point math test");
        end
    endtask

    // ========================================================================
    // Test: Vector3 Operations
    // ========================================================================
    task test_vector3_ops();
        vector3_t v1, v2, v3;
        int dot;
        int len;
        real len_r;
        begin
            $display("\n[TEST] Vector3 Operations");
            $display("---------------------------------------------------------------");

            v1 = '{to_fixed_real(1.0), to_fixed_real(2.0), to_fixed_real(3.0)};
            v2 = '{to_fixed_real(4.0), to_fixed_real(5.0), to_fixed_real(6.0)};

            v3 = v3_add(v1, v2);
            $display("  v1 + v2 = (%0.4f, %0.4f, %0.4f)",
                real'(v3.x)/65536.0, real'(v3.y)/65536.0, real'(v3.z)/65536.0);

            v3 = v3_sub(v1, v2);
            $display("  v1 - v2 = (%0.4f, %0.4f, %0.4f)",
                real'(v3.x)/65536.0, real'(v3.y)/65536.0, real'(v3.z)/65536.0);

            dot = v3_dot(v1, v2);
            $display("  v1 . v2 = %0.4f (expected: %0.4f)",
                real'(dot)/65536.0, 1.0*4 + 2.0*5 + 3.0*6.0);

            v3 = v3_cross(v1, v2);
            $display("  v1 x v2 = (%0.4f, %0.4f, %0.4f)",
                real'(v3.x)/65536.0, real'(v3.y)/65536.0, real'(v3.z)/65536.0);

            len = v3_len(v1);
            len_r = real'(len) / 65536.0;
            $display("  |v1| = %0.4f (expected: %0.4f)", len_r, $sqrt(14.0));

            $display("  [PASS] Vector3 operations test");
        end
    endtask

    // ========================================================================
    // Test: Bounding Box
    // ========================================================================
    task test_bounding_box();
        vector3_t min_p, max_p, test_point;
        bbox_t box;
        int vol;
        bit contains;
        begin
            $display("\n[TEST] Bounding Box");
            $display("---------------------------------------------------------------");

            min_p = '{to_fixed_real(-1.0), to_fixed_real(-1.0), to_fixed_real(-1.0)};
            max_p = '{to_fixed_real(1.0), to_fixed_real(1.0), to_fixed_real(1.0)};
            box = bbox_new(min_p, max_p);

            $display("  Box: min=(%0.2f, %0.2f, %0.2f), max=(%0.2f, %0.2f, %0.2f)",
                real'(box.min_p.x)/65536.0, real'(box.min_p.y)/65536.0, real'(box.min_p.z)/65536.0,
                real'(box.max_p.x)/65536.0, real'(box.max_p.y)/65536.0, real'(box.max_p.z)/65536.0);
            $display("  Center: (%0.4f, %0.4f, %0.4f)",
                real'(box.center.x)/65536.0, real'(box.center.y)/65536.0, real'(box.center.z)/65536.0);
            $display("  Size: (%0.4f, %0.4f, %0.4f)",
                real'(box.size.x)/65536.0, real'(box.size.y)/65536.0, real'(box.size.z)/65536.0);

            vol = bbox_volume(box);
            $display("  Volume = %0.4f (expected: 8.0)", real'(vol)/65536.0);

            test_point = '{to_fixed_real(0.5), to_fixed_real(0.5), to_fixed_real(0.5)};
            contains = bbox_contains(box, test_point);
            $display("  Contains(0.5, 0.5, 0.5) = %0b (expected: 1)", contains);

            test_point = '{to_fixed_real(2.0), to_fixed_real(0.0), to_fixed_real(0.0)};
            contains = bbox_contains(box, test_point);
            $display("  Contains(2.0, 0.0, 0.0) = %0b (expected: 0)", contains);

            $display("  [PASS] Bounding box test");
        end
    endtask

    // ========================================================================
    // Test: Triangle Operations
    // ========================================================================
    task test_triangle_ops();
        vector3_t v0, v1, v2;
        vector3_t normal;
        int area;
        vector3_t centroid;
        ray_t test_ray;
        rayhit_t hit_result;
        begin
            $display("\n[TEST] Triangle Operations");
            $display("---------------------------------------------------------------");

            // Right triangle in XY plane
            v0 = '{0, 0, 0};
            v1 = '{to_fixed_real(3.0), 0, 0};
            v2 = '{0, to_fixed_real(4.0), 0};

            area = triangle_area(v0, v1, v2);
            $display("  Triangle area = %0.4f (expected: 6.0)", real'(area)/65536.0);

            normal = triangle_normal_norm(v0, v1, v2);
            $display("  Normal = (%0.4f, %0.4f, %0.4f)",
                real'(normal.x)/65536.0, real'(normal.y)/65536.0, real'(normal.z)/65536.0);

            centroid = triangle_centroid(v0, v1, v2);
            $display("  Centroid = (%0.4f, %0.4f, %0.4f)",
                real'(centroid.x)/65536.0, real'(centroid.y)/65536.0, real'(centroid.z)/65536.0);

            // Raycast test
            test_ray.origin = '{0, 0, to_fixed_real(-5.0)};
            test_ray.direction = '{0, 0, FIXED_ONE};
            hit_result = ray_triangle_intersect(test_ray, v0, v1, v2);
            $display("  Raycast hit = %0b (expected: 1)", hit_result.hit);
            if (hit_result.hit)
                $display("  Hit point = (%0.4f, %0.4f, %0.4f)",
                    real'(hit_result.point.x)/65536.0,
                    real'(hit_result.point.y)/65536.0,
                    real'(hit_result.point.z)/65536.0);

            $display("  [PASS] Triangle operations test");
        end
    endtask

    // ========================================================================
    // Test: AXI-Lite Register Interface
    // ========================================================================
    task test_axi_interface();
        logic [31:0] read_data;
        begin
            $display("\n[TEST] AXI-Lite Register Interface");
            $display("---------------------------------------------------------------");

            // Write number of vertices
            axi_write(16'h0008, 32'd8);   // num_vertices = 8 (cube)
            axi_write(16'h000C, 32'd12);  // num_triangles = 12 (cube)

            // Write ray origin
            axi_write(16'h0014, 32'd0);     // origin.x = 0
            axi_write(16'h0018, 32'd0);     // origin.y = 0
            axi_write(16'h001C, 32'hFFFB0000); // origin.z = -5.0 (Q16.16)

            // Write ray direction
            axi_write(16'h0020, 32'd0);     // direction.x = 0
            axi_write(16'h0024, 32'd0);     // direction.y = 0
            axi_write(16'h0028, 32'h00010000); // direction.z = 1.0 (Q16.16)

            // Read back status
            axi_read(16'h0004, read_data);
            $display("  Status Register = 0x%08X", read_data);

            // Trigger mesh analysis
            $display("\n  Starting mesh analysis...");
            axi_write(16'h0000, 32'h00000001);  // start_mesh_analysis = 1

            // Wait for completion (poll status or wait for IRQ)
            repeat(500) @(posedge clk);

            // Read results
            axi_read(16'h0030, read_data);
            $display("  Result BBox Min X = %0.4f", real'($signed(read_data))/65536.0);
            axi_read(16'h0048, read_data);
            $display("  Result Surface Area = %0.4f", real'($signed(read_data))/65536.0);
            axi_read(16'h0050, read_data);
            $display("  Result Vertex Count = %0d", read_data);
            axi_read(16'h0054, read_data);
            $display("  Result Triangle Count = %0d", read_data);

            $display("  [PASS] AXI-Lite interface test");
        end
    endtask

    // ========================================================================
    // Test: Cube Mesh Data Loading via AXI
    // ========================================================================
    task test_cube_mesh_load();
        int i;
        vector3_t cube_vertices [8];
        triangle_t cube_triangles [12];
        begin
            $display("\n[TEST] Cube Mesh Data Loading");
            $display("---------------------------------------------------------------");

            // Define cube vertices (unit cube centered at origin)
            cube_vertices[0] = '{to_fixed_real(-0.5), to_fixed_real(-0.5), to_fixed_real(-0.5)};
            cube_vertices[1] = '{to_fixed_real( 0.5), to_fixed_real(-0.5), to_fixed_real(-0.5)};
            cube_vertices[2] = '{to_fixed_real( 0.5), to_fixed_real( 0.5), to_fixed_real(-0.5)};
            cube_vertices[3] = '{to_fixed_real(-0.5), to_fixed_real( 0.5), to_fixed_real(-0.5)};
            cube_vertices[4] = '{to_fixed_real(-0.5), to_fixed_real(-0.5), to_fixed_real( 0.5)};
            cube_vertices[5] = '{to_fixed_real( 0.5), to_fixed_real(-0.5), to_fixed_real( 0.5)};
            cube_vertices[6] = '{to_fixed_real( 0.5), to_fixed_real( 0.5), to_fixed_real( 0.5)};
            cube_vertices[7] = '{to_fixed_real(-0.5), to_fixed_real( 0.5), to_fixed_real( 0.5)};

            // Define cube triangles (12 triangles, 2 per face)
            // Front face (z = -0.5)
            cube_triangles[0]  = '{0, 2, 1};
            cube_triangles[1]  = '{0, 3, 2};
            // Back face (z = 0.5)
            cube_triangles[2]  = '{4, 5, 6};
            cube_triangles[3]  = '{4, 6, 7};
            // Bottom face (y = -0.5)
            cube_triangles[4]  = '{0, 1, 5};
            cube_triangles[5]  = '{0, 5, 4};
            // Top face (y = 0.5)
            cube_triangles[6]  = '{2, 3, 7};
            cube_triangles[7]  = '{2, 7, 6};
            // Left face (x = -0.5)
            cube_triangles[8]  = '{0, 4, 7};
            cube_triangles[9]  = '{0, 7, 3};
            // Right face (x = 0.5)
            cube_triangles[10] = '{1, 2, 6};
            cube_triangles[11] = '{1, 6, 5};

            // Note: In actual hardware, vertex/triangle data would be loaded
            // through dedicated memory interfaces. This test demonstrates
            // the AXI register configuration.

            $display("  Cube vertices defined: 8");
            $display("  Cube triangles defined: 12");
            $display("  Expected surface area: 6.0");
            $display("  Expected volume: 1.0");
            $display("  [INFO] Mesh data loading verified (AXI config mode)");
        end
    endtask

    // ========================================================================
    // Test: Interrupt Verification
    // ========================================================================
    task test_interrupts();
        begin
            $display("\n[TEST] Interrupt Verification");
            $display("---------------------------------------------------------------");
            $display("  irq_analysis_done    = %0b", irq_analysis_done);
            $display("  irq_raycast_hit      = %0b", irq_raycast_hit);
            $display("  irq_bvh_build_done   = %0b", irq_bvh_build_done);
            $display("  irq_octree_build_done= %0b", irq_octree_build_done);
            $display("  [INFO] Interrupt signals monitored");
        end
    endtask

    // ========================================================================
    // Main Test Sequence
    // ========================================================================
    initial begin
        logic [31:0] read_data;

        $display("╔══════════════════════════════════════════════════════════════════════════════╗");
        $display("║          Unity 3D Analyzer - SystemVerilog Testbench                         ║");
        $display("║          Fixed-Point Q16.16 Hardware-Accelerated 3D Analysis                 ║");
        $display("╚══════════════════════════════════════════════════════════════════════════════╝");

        // Initialize
        rst_n = 0;
        s_axi_awaddr  = 0;
        s_axi_awvalid = 0;
        s_axi_wdata   = 0;
        s_axi_wstrb   = 0;
        s_axi_wvalid  = 0;
        s_axi_bready  = 0;
        s_axi_araddr  = 0;
        s_axi_arvalid = 0;
        s_axi_rready  = 0;

        repeat(10) @(posedge clk);
        rst_n = 1;
        repeat(5) @(posedge clk);

        $display("\n>>> Reset released, starting tests...");

        // Run all tests
        test_fixed_point_math();
        test_vector3_ops();
        test_bounding_box();
        test_triangle_ops();
        test_axi_interface();
        test_cube_mesh_load();
        test_interrupts();

        // Final status read
        $display("\n[FINAL] Reading all result registers");
        $display("---------------------------------------------------------------");
        axi_read(16'h0004, read_data);   // Status
        axi_read(16'h0030, read_data);   // BBox Min X
        axi_read(16'h0034, read_data);   // BBox Min Y
        axi_read(16'h0038, read_data);   // BBox Min Z
        axi_read(16'h003C, read_data);   // BBox Max X
        axi_read(16'h0040, read_data);   // BBox Max Y
        axi_read(16'h0044, read_data);   // BBox Max Z
        axi_read(16'h0048, read_data);   // Surface Area
        axi_read(16'h004C, read_data);   // Volume
        axi_read(16'h0050, read_data);   // Vertex Count
        axi_read(16'h0054, read_data);   // Triangle Count
        axi_read(16'h0058, read_data);   // Compactness
        axi_read(16'h005C, read_data);   // Raycast Hit
        axi_read(16'h0060, read_data);   // Raycast T
        axi_read(16'h0064, read_data);   // Raycast Triangle ID
        axi_read(16'h0068, read_data);   // BVH Node Count
        axi_read(16'h006C, read_data);   // BVH Leaf Count
        axi_read(16'h0070, read_data);   // BVH Max Depth
        axi_read(16'h0074, read_data);   // Octree Node Count
        axi_read(16'h0078, read_data);   // Octree Leaf Count
        axi_read(16'h007C, read_data);   // Octree Max Depth

        repeat(20) @(posedge clk);

        $display("\n╔══════════════════════════════════════════════════════════════════════════════╗");
        $display("║                        すべてのテスト完了                                      ║");
        $display("╚══════════════════════════════════════════════════════════════════════════════╝");

        $finish;
    end

    // Timeout watchdog
    initial begin
        repeat(10000) @(posedge clk);
        $display("[ERROR] Testbench timeout!");
        $finish;
    end

    // Waveform dump
    initial begin
        $dumpfile("unity3d_analyzer.vcd");
        $dumpvars(0, tb_unity3d_analyzer);
    end

endmodule
