`timescale 1ns/1ps
`include "../rtl/fifo_params.vh"

// Shared flush fixture for the two opposing policies.
//
// The SAME stimulus sequence (two queues A and B, identical cycle timing) is
// compiled twice:
//   iverilog -DPOLICY_DROP    -> FLUSH_DROP_PASS    (bytes vanish)
//   iverilog -DPOLICY_CAPTURE -> FLUSH_CAPTURE_PASS (ordered capture account)
//
// Evidence emitted to the log / account file:
//   FIXTURE_BEGIN / FLUSH_LAUNCH / FLUSH_EDGE (pinned to cycle + time)
//   WAVE   q=<A|B> cyc=<n> ...      compact per-cycle waveform excerpt
//   LEVEL_CHECK / POST_FLUSH / ISOLATION_CHECK
//   DELIVERY_LEDGER (normal read path) and CAPTURE_LEDGER + ACCOUNT file
// The Python harness independently re-parses these and cross-checks the two
// policy runs for opposite fates, order/completeness, ghost exclusion and
// A<->B isolation. This TB only self-checks the DUT under its own face.
module tb_flush_fixture;
    localparam integer DATA_W = `FIFO_DATA_W;
    localparam integer DEPTH  = `FIFO_DEPTH;
    localparam integer ADDR_W = `FIFO_ADDR_W;
    localparam integer AF_LVL = `FIFO_AF_LEVEL;
    localparam integer AE_LVL = `FIFO_AE_LEVEL;
    localparam integer FLUSH_WIN = 16; // fixed drain window, identical in both faces

`ifdef POLICY_CAPTURE
    localparam integer CAP_FACE = 1;
    `define POLICY_TAG "capture"
`else
    localparam integer CAP_FACE = 0;
    `define POLICY_TAG "drop"
`endif

    reg                  clk;
    reg                  rst_n;

    // Queue A signals
    reg                  wr_a;
    reg  [DATA_W-1:0]    wd_a;
    reg                  rd_a;
    wire [DATA_W-1:0]    rd_d_a;
    wire                 full_a, empty_a, af_a, ae_a;
    wire [ADDR_W:0]      lvl_a;
    reg                  fl_a;
    reg                  fmode_a;
    wire                 capv_a, caplast_a, capbusy_a;
    wire [DATA_W-1:0]    capd_a;
    wire [ADDR_W:0]      capcnt_a;

    // Queue B signals
    reg                  wr_b;
    reg  [DATA_W-1:0]    wd_b;
    reg                  rd_b;
    wire [DATA_W-1:0]    rd_d_b;
    wire                 full_b, empty_b, af_b, ae_b;
    wire [ADDR_W:0]      lvl_b;
    reg                  fl_b;
    reg                  fmode_b;
    wire                 capv_b, caplast_b, capbusy_b;
    wire [DATA_W-1:0]    capd_b;
    wire [ADDR_W:0]      capcnt_b;

    integer cycle;
    integer errors;
    integer acc_fd;

    // Per-round captured bytes (index restarts at 0 for every flush round).
    reg [DATA_W-1:0] cap_acc_a [0:255];
    reg [DATA_W-1:0] cap_acc_b [0:255];
    integer cap_n_a;
    integer cap_n_b;
    integer cur_rid_a;
    integer cur_rid_b;

    integer i;
    integer k;

    sync_fifo #(
        .DATA_W(DATA_W), .DEPTH(DEPTH), .ADDR_W(ADDR_W),
        .AF_LEVEL(AF_LVL), .AE_LEVEL(AE_LVL),
        .FLUSH_CAPTURE(CAP_FACE)
    ) dutA (
        .clk(clk), .rst_n(rst_n),
        .wr_en(wr_a), .wr_data(wd_a),
        .rd_en(rd_a), .rd_data(rd_d_a),
        .full(full_a), .empty(empty_a),
        .almost_full(af_a), .almost_empty(ae_a), .level(lvl_a),
        .flush(fl_a), .flush_mode(fmode_a),
        .cap_valid(capv_a), .cap_data(capd_a), .cap_last(caplast_a),
        .cap_busy(capbusy_a), .cap_count(capcnt_a)
    );

    sync_fifo #(
        .DATA_W(DATA_W), .DEPTH(DEPTH), .ADDR_W(ADDR_W),
        .AF_LEVEL(AF_LVL), .AE_LEVEL(AE_LVL),
        .FLUSH_CAPTURE(CAP_FACE)
    ) dutB (
        .clk(clk), .rst_n(rst_n),
        .wr_en(wr_b), .wr_data(wd_b),
        .rd_en(rd_b), .rd_data(rd_d_b),
        .full(full_b), .empty(empty_b),
        .almost_full(af_b), .almost_empty(ae_b), .level(lvl_b),
        .flush(fl_b), .flush_mode(fmode_b),
        .cap_valid(capv_b), .cap_data(capd_b), .cap_last(caplast_b),
        .cap_busy(capbusy_b), .cap_count(capcnt_b)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    always @(posedge clk) cycle = cycle + 1;

    // Compact waveform excerpt: one pinned row per queue per cycle. The row
    // whose cyc equals FLUSH_EDGE.edge_cycle carries flush=1 at the edge.
    always @(posedge clk) begin
        #1;
        $display("WAVE q=A cyc=%0d flush=%b face=%0d wr=%b wd=%02h lvl=%0d empty=%b full=%b capv=%b capd=%02h caplast=%b capbusy=%b capcnt=%0d",
                 cycle, fl_a, CAP_FACE, wr_a, wd_a, lvl_a, empty_a, full_a,
                 capv_a, capd_a, caplast_a, capbusy_a, capcnt_a);
        $display("WAVE q=B cyc=%0d flush=%b face=%0d wr=%b wd=%02h lvl=%0d empty=%b full=%b capv=%b capd=%02h caplast=%b capbusy=%b capcnt=%0d",
                 cycle, fl_b, CAP_FACE, wr_b, wd_b, lvl_b, empty_b, full_b,
                 capv_b, capd_b, caplast_b, capbusy_b, capcnt_b);
    end

    // Capture account monitors: record every ordered capture beat as it streams.
    always @(posedge clk) begin
        #1;
        if (capv_a === 1'b1) begin
            cap_acc_a[cap_n_a] = capd_a;
            $display("CAPTURE_LEDGER q=A rid=%0d cyc=%0d idx=%0d data=%02h last=%b cnt=%0d",
                     cur_rid_a, cycle, cap_n_a, capd_a, caplast_a, capcnt_a);
            if (acc_fd != 0)
                $fdisplay(acc_fd, "ACCOUNT q=A rid=%0d idx=%0d data=%02h last=%b",
                          cur_rid_a, cap_n_a, capd_a, caplast_a);
            cap_n_a = cap_n_a + 1;
        end
    end

    always @(posedge clk) begin
        #1;
        if (capv_b === 1'b1) begin
            cap_acc_b[cap_n_b] = capd_b;
            $display("CAPTURE_LEDGER q=B rid=%0d cyc=%0d idx=%0d data=%02h last=%b cnt=%0d",
                     cur_rid_b, cycle, cap_n_b, capd_b, caplast_b, capcnt_b);
            if (acc_fd != 0)
                $fdisplay(acc_fd, "ACCOUNT q=B rid=%0d idx=%0d data=%02h last=%b",
                          cur_rid_b, cap_n_b, capd_b, caplast_b);
            cap_n_b = cap_n_b + 1;
        end
    end

    task automatic push_a(input [DATA_W-1:0] d);
        begin
            @(posedge clk); #1;
            wr_a = 1'b1;
            wd_a = d;
            @(posedge clk); #1;
            wr_a = 1'b0;
        end
    endtask

    task automatic push_b(input [DATA_W-1:0] d);
        begin
            @(posedge clk); #1;
            wr_b = 1'b1;
            wd_b = d;
            @(posedge clk); #1;
            wr_b = 1'b0;
        end
    endtask

    // Sample head on the settled window, log the delivery, then pop.
    task automatic deliver_a(input integer seq, input integer order,
                             input [DATA_W-1:0] exp);
        begin
            @(posedge clk); #1;
            if (empty_a === 1'b1) begin
                $display("FAIL DELIVERY q=A seq=%0d order=%0d unexpected_empty", seq, order);
                errors = errors + 1;
            end else begin
                if (rd_d_a !== exp) begin
                    $display("FAIL DELIVERY q=A seq=%0d order=%0d got=%02h exp=%02h",
                             seq, order, rd_d_a, exp);
                    errors = errors + 1;
                end
                $display("DELIVERY_LEDGER q=A seq=%0d order=%0d data=%02h", seq, order, rd_d_a);
                rd_a = 1'b1;
                @(posedge clk); #1;
                rd_a = 1'b0;
            end
        end
    endtask

    task automatic deliver_b(input integer seq, input integer order,
                             input [DATA_W-1:0] exp);
        begin
            @(posedge clk); #1;
            if (empty_b === 1'b1) begin
                $display("FAIL DELIVERY q=B seq=%0d order=%0d unexpected_empty", seq, order);
                errors = errors + 1;
            end else begin
                if (rd_d_b !== exp) begin
                    $display("FAIL DELIVERY q=B seq=%0d order=%0d got=%02h exp=%02h",
                             seq, order, rd_d_b, exp);
                    errors = errors + 1;
                end
                $display("DELIVERY_LEDGER q=B seq=%0d order=%0d data=%02h", seq, order, rd_d_b);
                rd_b = 1'b1;
                @(posedge clk); #1;
                rd_b = 1'b0;
            end
        end
    endtask

    // Drive the flush pulse on one pinned edge. ghost_en presents a write on
    // the SAME flush edge (must be suppressed, never posted).
    task automatic launch_flush_a(input integer rid, input integer ghost_en,
                                  input [DATA_W-1:0] ghost);
        integer pre_lvl;
        begin
            @(posedge clk); #1;
            cap_n_a = 0;
            cur_rid_a = rid;
            pre_lvl = lvl_a; // occupancy before the flush edge is sampled
            $display("FLUSH_LAUNCH q=A rid=%0d cyc=%0d pre_level=%0d ghost=%0s%02h",
                     rid, cycle, pre_lvl, ghost_en ? "on:" : "off", ghost);
            fl_a = 1'b1;
            if (ghost_en) begin
                wr_a = 1'b1;
                wd_a = ghost;
            end else begin
                wr_a = 1'b0;
            end
            @(posedge clk); #2; // the edge that samples flush = the pinned edge
            $display("FLUSH_EDGE q=A rid=%0d edge_cycle=%0d time=%0t policy=%s face=%0d pre_level=%0d",
                     rid, cycle, $time, `POLICY_TAG, CAP_FACE, pre_lvl);
            fl_a = 1'b0;
            wr_a = 1'b0;
        end
    endtask

    task automatic launch_flush_b(input integer rid, input integer ghost_en,
                                   input [DATA_W-1:0] ghost);
        integer pre_lvl;
        begin
            @(posedge clk); #1;
            cap_n_b = 0;
            cur_rid_b = rid;
            pre_lvl = lvl_b; // occupancy before the flush edge is sampled
            $display("FLUSH_LAUNCH q=B rid=%0d cyc=%0d pre_level=%0d ghost=%0s%02h",
                     rid, cycle, pre_lvl, ghost_en ? "on:" : "off", ghost);
            fl_b = 1'b1;
            if (ghost_en) begin
                wr_b = 1'b1;
                wd_b = ghost;
            end else begin
                wr_b = 1'b0;
            end
            @(posedge clk); #2;
            $display("FLUSH_EDGE q=B rid=%0d edge_cycle=%0d time=%0t policy=%s face=%0d pre_level=%0d",
                     rid, cycle, $time, `POLICY_TAG, CAP_FACE, pre_lvl);
            fl_b = 1'b0;
            wr_b = 1'b0;
        end
    endtask

    // Fixed-length drain window so the two policy builds keep identical edge
    // numbering for every later flush (same edge positions across faces).
    task automatic flush_window;
        integer w;
        begin
            for (w = 0; w < FLUSH_WIN; w = w + 1)
                @(posedge clk);
            #1;
        end
    endtask

    task automatic post_flush_a(input integer rid);
        begin
            $display("POST_FLUSH q=A rid=%0d level=%0d empty=%b full=%b capbusy=%b",
                     rid, lvl_a, empty_a, full_a, capbusy_a);
            if (lvl_a !== 0 || empty_a !== 1'b1) begin
                $display("FAIL POST_FLUSH q=A rid=%0d level=%0d empty=%b", rid, lvl_a, empty_a);
                errors = errors + 1;
            end
        end
    endtask

    task automatic post_flush_b(input integer rid);
        begin
            $display("POST_FLUSH q=B rid=%0d level=%0d empty=%b full=%b capbusy=%b",
                     rid, lvl_b, empty_b, full_b, capbusy_b);
            if (lvl_b !== 0 || empty_b !== 1'b1) begin
                $display("FAIL POST_FLUSH q=B rid=%0d level=%0d empty=%b", rid, lvl_b, empty_b);
                errors = errors + 1;
            end
        end
    endtask

    initial begin
        errors = 0;
        cycle = 0;
        acc_fd = 0;
        cap_n_a = 0;
        cap_n_b = 0;
        cur_rid_a = 0;
        cur_rid_b = 0;
        clk = 1'b0;
        rst_n = 1'b1;
        wr_a = 1'b0; wd_a = 8'h00; rd_a = 1'b0;
        wr_b = 1'b0; wd_b = 8'h00; rd_b = 1'b0;
        fl_a = 1'b0; fl_b = 1'b0;
        fmode_a = CAP_FACE[0];
        fmode_b = CAP_FACE[0];

        $dumpfile("data/runs/flush_fixture.vcd");
        $dumpvars(0, tb_flush_fixture);
        acc_fd = $fopen("data/runs/flush_account.out", "w");
        if (acc_fd != 0)
            $fdisplay(acc_fd, "# flush account policy=%s fixture=flush_isolation_v1", `POLICY_TAG);

        $display("FIXTURE_BEGIN id=flush_isolation_v1 policy=%s face=%0d", `POLICY_TAG, CAP_FACE);

        rst_n = 1'b0;
        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        @(posedge clk); #1;

        // ---- 0) No-flush daily灌排 on both queues (must keep working) ----
        for (i = 0; i < 3; i = i + 1)
            push_a(8'h11 + i[7:0]);
        deliver_a(1, 0, 8'h11);
        deliver_a(1, 1, 8'h12);
        deliver_a(1, 2, 8'h13);
        if (lvl_a !== 0 || empty_a !== 1'b1) begin
            $display("FAIL daily A drain level=%0d empty=%b", lvl_a, empty_a);
            errors = errors + 1;
        end

        for (i = 0; i < 2; i = i + 1)
            push_b(8'h21 + i[7:0]);
        deliver_b(1, 0, 8'h21);
        deliver_b(1, 1, 8'h22);
        if (lvl_b !== 0 || empty_b !== 1'b1) begin
            $display("FAIL daily B drain level=%0d empty=%b", lvl_b, empty_b);
            errors = errors + 1;
        end

        // ---- 1) A round 1: seven bytes A0..A6; B holds B0..B4 ----
        for (i = 0; i < 7; i = i + 1)
            push_a(8'hA0 + i[7:0]);
        $display("LEVEL_CHECK q=A rid=1 phase=fill level=%0d exp=7 %s",
                 lvl_a, (lvl_a == 7) ? "OK" : "BAD");
        if (lvl_a != 7) errors = errors + 1;

        for (i = 0; i < 5; i = i + 1)
            push_b(8'hB0 + i[7:0]);
        $display("LEVEL_CHECK q=B rid=1 phase=hold level=%0d exp=5 %s",
                 lvl_b, (lvl_b == 5) ? "OK" : "BAD");
        if (lvl_b != 5) errors = errors + 1;

        // Pinned flush on A with a coincident ghost write 0xEE on the same edge.
        launch_flush_a(1, 1'b1, 8'hEE);
        flush_window();
        post_flush_a(1);

        if (cap_n_a != (CAP_FACE ? 7 : 0)) begin
            $display("FAIL CAPTURE_COUNT q=A rid=1 got=%0d exp=%0d", cap_n_a, CAP_FACE ? 7 : 0);
            errors = errors + 1;
        end
        if (CAP_FACE) begin
            for (k = 0; k < 7; k = k + 1) begin
                if (cap_acc_a[k] !== (8'hA0 + k[7:0])) begin
                    $display("FAIL CAPTURE_ORDER q=A rid=1 idx=%0d got=%02h exp=%02h",
                             k, cap_acc_a[k], 8'hA0 + k[7:0]);
                    errors = errors + 1;
                end
                if (cap_acc_a[k] === 8'hEE) begin
                    $display("FAIL GHOST_CAPTURE q=A rid=1 idx=%0d", k);
                    errors = errors + 1;
                end
            end
        end
        $display("CAPTURE_CHECK q=A rid=1 n=%0d policy=%s %s",
                 cap_n_a, `POLICY_TAG,
                 ((CAP_FACE && cap_n_a == 7) || (!CAP_FACE && cap_n_a == 0)) ? "OK" : "BAD");

        // B must be untouched by A's flush: still holding all five bytes.
        $display("ISOLATION_CHECK q=B after=qA:r1 level=%0d exp=5 %s",
                 lvl_b, (lvl_b == 5) ? "OK" : "BAD");
        if (lvl_b != 5) errors = errors + 1;

        // ---- 2) B's held bytes drain through the normal delivery path ----
        for (k = 0; k < 5; k = k + 1)
            deliver_b(2, k, 8'hB0 + k[7:0]);
        if (lvl_b !== 0 || empty_b !== 1'b1) begin
            $display("FAIL B held drain level=%0d empty=%b", lvl_b, empty_b);
            errors = errors + 1;
        end

        // ---- 3) A alive after the flush face: sentinel delivery 0x1A ----
        push_a(8'h1A);
        deliver_a(2, 0, 8'h1A);
        if (lvl_a !== 0 || empty_a !== 1'b1) begin
            $display("FAIL A post-r1 alive level=%0d empty=%b", lvl_a, empty_a);
            errors = errors + 1;
        end

        // ---- 4) Load B's own flush span D0..D3, then A round 2 C0..C4 ----
        for (i = 0; i < 4; i = i + 1)
            push_b(8'hD0 + i[7:0]);
        $display("LEVEL_CHECK q=B rid=1 phase=flushfill level=%0d exp=4 %s",
                 lvl_b, (lvl_b == 4) ? "OK" : "BAD");
        if (lvl_b != 4) errors = errors + 1;

        for (i = 0; i < 5; i = i + 1)
            push_a(8'hC0 + i[7:0]);
        $display("LEVEL_CHECK q=A rid=2 phase=fill level=%0d exp=5 %s",
                 lvl_a, (lvl_a == 5) ? "OK" : "BAD");
        if (lvl_a != 5) errors = errors + 1;

        // Second flush on A at another pinned edge (clean write side).
        launch_flush_a(2, 1'b0, 8'h00);
        flush_window();
        post_flush_a(2);

        if (cap_n_a != (CAP_FACE ? 5 : 0)) begin
            $display("FAIL CAPTURE_COUNT q=A rid=2 got=%0d exp=%0d", cap_n_a, CAP_FACE ? 5 : 0);
            errors = errors + 1;
        end
        if (CAP_FACE) begin
            for (k = 0; k < 5; k = k + 1) begin
                if (cap_acc_a[k] !== (8'hC0 + k[7:0])) begin
                    $display("FAIL CAPTURE_ORDER q=A rid=2 idx=%0d got=%02h exp=%02h",
                             k, cap_acc_a[k], 8'hC0 + k[7:0]);
                    errors = errors + 1;
                end
            end
        end
        $display("CAPTURE_CHECK q=A rid=2 n=%0d policy=%s %s",
                 cap_n_a, `POLICY_TAG,
                 ((CAP_FACE && cap_n_a == 5) || (!CAP_FACE && cap_n_a == 0)) ? "OK" : "BAD");

        // B still holds D0..D3 while A flushes round 2.
        $display("ISOLATION_CHECK q=B after=qA:r2 level=%0d exp=4 %s",
                 lvl_b, (lvl_b == 4) ? "OK" : "BAD");
        if (lvl_b != 4) errors = errors + 1;

        // ---- 5) A sentinel 0x2A after round 2 ----
        push_a(8'h2A);
        deliver_a(3, 0, 8'h2A);
        if (lvl_a !== 0 || empty_a !== 1'b1) begin
            $display("FAIL A post-r2 alive level=%0d empty=%b", lvl_a, empty_a);
            errors = errors + 1;
        end

        // ---- 6) B's own flush: D0..D3 must land in B's account only ----
        launch_flush_b(1, 1'b0, 8'h00);
        flush_window();
        post_flush_b(1);

        if (cap_n_b != (CAP_FACE ? 4 : 0)) begin
            $display("FAIL CAPTURE_COUNT q=B rid=1 got=%0d exp=%0d", cap_n_b, CAP_FACE ? 4 : 0);
            errors = errors + 1;
        end
        if (CAP_FACE) begin
            for (k = 0; k < 4; k = k + 1) begin
                if (cap_acc_b[k] !== (8'hD0 + k[7:0])) begin
                    $display("FAIL CAPTURE_ORDER q=B rid=1 idx=%0d got=%02h exp=%02h",
                             k, cap_acc_b[k], 8'hD0 + k[7:0]);
                    errors = errors + 1;
                end
                // No A-sequence byte may ever leak into B's account.
                if ((cap_acc_b[k] >= 8'hA0 && cap_acc_b[k] <= 8'hA6) ||
                    (cap_acc_b[k] >= 8'hC0 && cap_acc_b[k] <= 8'hC4)) begin
                    $display("FAIL CROSS_QUEUE q=B account got A byte %02h", cap_acc_b[k]);
                    errors = errors + 1;
                end
            end
        end
        $display("CAPTURE_CHECK q=B rid=1 n=%0d policy=%s %s",
                 cap_n_b, `POLICY_TAG,
                 ((CAP_FACE && cap_n_b == 4) || (!CAP_FACE && cap_n_b == 0)) ? "OK" : "BAD");

        // A is empty after its own rounds; B's flush must not change A.
        $display("ISOLATION_CHECK q=A after=qB:r1 level=%0d exp=0 %s",
                 lvl_a, (lvl_a == 0) ? "OK" : "BAD");
        if (lvl_a != 0) errors = errors + 1;

        // ---- 7) B alive sentinel 0x3A after its flush ----
        push_b(8'h3A);
        deliver_b(3, 0, 8'h3A);
        if (lvl_b !== 0 || empty_b !== 1'b1) begin
            $display("FAIL B post-flush alive level=%0d empty=%b", lvl_b, empty_b);
            errors = errors + 1;
        end

        // ---- 8) Flush an already-empty A: pinned edge, zero capture beats ----
        launch_flush_a(3, 1'b0, 8'h00);
        flush_window();
        post_flush_a(3);
        if (cap_n_a != 0) begin
            $display("FAIL EMPTY_FLUSH q=A rid=3 captured=%0d", cap_n_a);
            errors = errors + 1;
        end
        $display("CAPTURE_CHECK q=A rid=3 n=%0d policy=%s OK", cap_n_a, `POLICY_TAG);

        if (acc_fd != 0) $fclose(acc_fd);

        $display("FLUSH_FIXTURE_DONE policy=%s errors=%0d", `POLICY_TAG, errors);
`ifdef POLICY_CAPTURE
        if (errors == 0)
            $display("FLUSH_CAPTURE_PASS fixture=flush_isolation_v1 edges=4 queues=2");
        else
            $display("FLUSH_CAPTURE_FAIL errors=%0d", errors);
`else
        if (errors == 0)
            $display("FLUSH_DROP_PASS fixture=flush_isolation_v1 edges=4 queues=2");
        else
            $display("FLUSH_DROP_FAIL errors=%0d", errors);
`endif
        $finish;
    end
endmodule
