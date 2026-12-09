// Synchronous write, same-cycle readable storage for the queue body.
// Two independent combinational read ports: the main delivery port and the
// flush-capture sweep port (the capture walk must not disturb the main rptr).
module fifo_mem #(
    parameter integer DATA_W = 8,
    parameter integer DEPTH  = 16,
    parameter integer ADDR_W = 4
) (
    input  wire                 clk,
    input  wire                 we,
    input  wire [ADDR_W-1:0]    waddr,
    input  wire [DATA_W-1:0]    wdata,
    input  wire [ADDR_W-1:0]    raddr,
    output wire [DATA_W-1:0]    rdata,
    input  wire [ADDR_W-1:0]    cap_raddr,
    output wire [DATA_W-1:0]    cap_rdata
);
    reg [DATA_W-1:0] mem [0:DEPTH-1];
    integer i;

    initial begin
        for (i = 0; i < DEPTH; i = i + 1)
            mem[i] = {DATA_W{1'b0}};
    end

    always @(posedge clk) begin
        if (we)
            mem[waddr] <= wdata;
    end

    // Main delivery read path (sample head before issuing pop).
    assign rdata = mem[raddr];

    // Flush-capture read path: walks the flushed span in original order.
    assign cap_rdata = mem[cap_raddr];
endmodule
