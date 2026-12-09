// Binary write/read pointers and occupancy count for a sync queue.
// `flush` is the flush pulse sampled at a posedge: it empties the live queue
// (pointers + count return to zero) WITHOUT being a reset — it is the flush
// main chain, separate from async rst_n and from mid-stream reset semantics.
module fifo_ptr #(
    parameter integer DEPTH  = 16,
    parameter integer ADDR_W = 4
) (
    input  wire                 clk,
    input  wire                 rst_n,
    input  wire                 flush,
    input  wire                 push,
    input  wire                 pop,
    output reg  [ADDR_W-1:0]    wptr,
    output reg  [ADDR_W-1:0]    rptr,
    output reg  [ADDR_W:0]      count,
    output wire                 full,
    output wire                 empty
);
    assign full  = (count == DEPTH[ADDR_W:0]);
    assign empty = (count == {(ADDR_W+1){1'b0}});

    wire do_push = push & ~full;
    wire do_pop  = pop  & ~empty;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wptr  <= {ADDR_W{1'b0}};
            rptr  <= {ADDR_W{1'b0}};
            count <= {(ADDR_W+1){1'b0}};
        end else if (flush === 1'b1) begin
            // Flush beat has priority: the live set becomes empty on this edge.
            wptr  <= {ADDR_W{1'b0}};
            rptr  <= {ADDR_W{1'b0}};
            count <= {(ADDR_W+1){1'b0}};
        end else begin
            if (do_push)
                wptr <= wptr + {{(ADDR_W-1){1'b0}}, 1'b1};
            if (do_pop)
                rptr <= rptr + {{(ADDR_W-1){1'b0}}, 1'b1};

            case ({do_push, do_pop})
                2'b10: count <= count + {{ADDR_W{1'b0}}, 1'b1};
                2'b01: count <= count - {{ADDR_W{1'b0}}, 1'b1};
                default: count <= count;
            endcase
        end
    end
endmodule
