// Top-level synchronous queue: storage + pointers + occupancy lamps.
// Flush chain: `flush` is a single-cycle pulse sampled at a posedge.
//   flush_mode / FLUSH_CAPTURE = 0 -> drop face: queue empties, bytes vanish.
//   flush_mode / FLUSH_CAPTURE = 1 -> capture face: queue empties and the
//                                     pre-flush bytes stream out in order on
//                                     the cap_* capture account port.
// The runtime `flush_mode` pin and the `FLUSH_CAPTURE` parameter are OR-ed,
// so either the policy build parameter or a driven mode pin selects a face.
`include "fifo_params.vh"

module sync_fifo #(
    parameter integer DATA_W         = `FIFO_DATA_W,
    parameter integer DEPTH          = `FIFO_DEPTH,
    parameter integer ADDR_W        = `FIFO_ADDR_W,
    parameter integer AF_LEVEL       = `FIFO_AF_LEVEL,
    parameter integer AE_LEVEL       = `FIFO_AE_LEVEL,
    parameter integer FLUSH_CAPTURE = 0
) (
    input  wire                 clk,
    input  wire                 rst_n,
    input  wire                 wr_en,
    input  wire [DATA_W-1:0]    wr_data,
    input  wire                 rd_en,
    output wire [DATA_W-1:0]    rd_data,
    output wire                 full,
    output wire                 empty,
    output wire                 almost_full,
    output wire                 almost_empty,
    output wire [ADDR_W:0]      level,

    // Flush main chain (distinct from rst_n / mid-stream reset).
    input  wire                 flush,
    input  wire                 flush_mode,   // 1 = capture face, 0 = drop face
    // Flush-capture account stream (valid/last framed, one ordered byte/cycle).
    output wire                 cap_valid,
    output wire [DATA_W-1:0]    cap_data,
    output wire                 cap_last,
    output wire                 cap_busy,
    output wire [ADDR_W:0]      cap_count
);
    wire [ADDR_W-1:0] wptr;
    wire [ADDR_W-1:0] rptr;
    wire              we;
    wire              ptr_full;
    wire              ptr_empty;

    wire [ADDR_W-1:0] cap_raddr;
    wire [DATA_W-1:0] cap_rdata;

    // Undriven mode pins (e.g. legacy testbenches) resolve to the parameter
    // default, which is the drop face; an undriven `flush` is never actioned.
    wire cap_face = (flush_mode === 1'b1) || (FLUSH_CAPTURE != 0);

    // Flush beat has priority over a coincident write: that write is not
    // enqueued, so it can never become a ghost entry in any account.
    // Strict compare keeps an undriven (z) legacy flush port inactive and
    // avoids x-propagation through the write enable.
    assign we = wr_en & ~ptr_full & (flush !== 1'b1);

    fifo_ptr #(
        .DEPTH(DEPTH),
        .ADDR_W(ADDR_W)
    ) u_ptr (
        .clk   (clk),
        .rst_n (rst_n),
        .flush (flush),
        .push  (wr_en),
        .pop   (rd_en),
        .wptr  (wptr),
        .rptr  (rptr),
        .count (level),
        .full  (ptr_full),
        .empty (ptr_empty)
    );

    fifo_mem #(
        .DATA_W(DATA_W),
        .DEPTH (DEPTH),
        .ADDR_W(ADDR_W)
    ) u_mem (
        .clk        (clk),
        .we         (we),
        .waddr      (wptr),
        .wdata      (wr_data),
        .raddr      (rptr),
        .rdata      (rd_data),
        .cap_raddr  (cap_raddr),
        .cap_rdata  (cap_rdata)
    );

    fifo_capture #(
        .DATA_W(DATA_W),
        .ADDR_W(ADDR_W)
    ) u_capture (
        .clk       (clk),
        .rst_n     (rst_n),
        .flush     (flush),
        .cap_face  (cap_face),
        .head_addr (rptr),
        .depth     (level),
        .cap_raddr (cap_raddr),
        .cap_rdata (cap_rdata),
        .cap_data  (cap_data),
        .cap_valid (cap_valid),
        .cap_last  (cap_last),
        .cap_busy  (cap_busy),
        .cap_count (cap_count)
    );

    fifo_flags #(
        .ADDR_W  (ADDR_W),
        .DEPTH   (DEPTH),
        .AF_LEVEL(AF_LEVEL),
        .AE_LEVEL(AE_LEVEL)
    ) u_flags (
        .level        (level),
        .full         (full),
        .empty        (empty),
        .almost_full  (almost_full),
        .almost_empty (almost_empty)
    );
endmodule
