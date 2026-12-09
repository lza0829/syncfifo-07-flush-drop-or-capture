// Flush-capture sweep for the synchronous queue.
//
// On the flush beat (posedge where `flush` is sampled high) in capture face
// (`cap_face=1`), the controller latches the pre-flush head address and the
// pre-flush occupancy, then walks the storage span through the dedicated
// capture read port, emitting one ordered byte per cycle on cap_data with
// cap_valid / cap_last framing. In drop face (`cap_face=0`) it stays idle:
// the flushed bytes are gone and no capture account is produced.
//
// All state is clocked; outputs are continuous assigns, so the block infers
// flip-flops only and never latches.
module fifo_capture #(
    parameter integer DATA_W = 8,
    parameter integer ADDR_W = 4
) (
    input  wire                 clk,
    input  wire                 rst_n,
    input  wire                 flush,
    input  wire                 cap_face,
    input  wire [ADDR_W-1:0]    head_addr,
    input  wire [ADDR_W:0]      depth,
    output wire [ADDR_W-1:0]    cap_raddr,
    input  wire [DATA_W-1:0]    cap_rdata,
    output wire [DATA_W-1:0]    cap_data,
    output wire                 cap_valid,
    output wire                 cap_last,
    output wire                 cap_busy,
    output wire [ADDR_W:0]      cap_count
);
    reg [ADDR_W-1:0] cap_addr;
    reg [ADDR_W:0]   left;
    reg              busy;
    reg [ADDR_W:0]   total;

    wire [ADDR_W:0] zero_cnt = {(ADDR_W+1){1'b0}};
    wire [ADDR_W:0] one_cnt  = {{ADDR_W{1'b0}}, 1'b1};

    assign cap_raddr  = cap_addr;
    assign cap_data   = cap_rdata;
    assign cap_valid  = busy && (left != zero_cnt);
    assign cap_last   = cap_valid && (left == one_cnt);
    assign cap_busy   = busy;
    assign cap_count  = total;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cap_addr <= {ADDR_W{1'b0}};
            left     <= zero_cnt;
            busy     <= 1'b0;
            total    <= zero_cnt;
        end else if ((flush === 1'b1) && (cap_face === 1'b1)) begin
            // Latch the span exactly as it stood before the flush edge.
            busy     <= (depth != zero_cnt);
            total    <= depth;
            left     <= depth;
            cap_addr <= head_addr;
        end else if (busy) begin
            if (left <= one_cnt) begin
                // Last beat has been presented; close the sweep next edge.
                busy <= 1'b0;
            end else begin
                left     <= left - one_cnt;
                cap_addr <= cap_addr + {{(ADDR_W-1){1'b0}}, 1'b1};
            end
        end
    end
endmodule
