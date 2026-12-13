// Lisa video page latch and MacPhail's 1989 X/Lisa MA21 multiplexer.
// The memory board ignores the bank request in all stock configurations.
module lisa_page_latch(
    input wire clk, dotck_en, reset_n, val_n,
    input wire [7:0] data,
    input wire video_cycle, cpu_owner,
    input wire [22:21] cpu_high,
    output wire [20:15] page,
    output wire led, bank
);
    logic val_prev;
    logic [7:0] latch;
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            latch <= 8'b0;
            val_prev <= 1'b1;
        end else if (dotck_en) begin
            if (!val_n && val_prev) latch <= data;
            val_prev <= val_n;
        end
    end

    assign page = latch[5:0];
    assign led = video_cycle ? latch[7] : 1'bz;
    // MacWorks maps $4xxxxx ROM space into upper RAM. DMA has no bank bit.
    assign bank = video_cycle ? latch[6] : (cpu_owner && (|cpu_high));
endmodule
