module filter_decimator #(
    parameter int NUM_SAMPLES = 8,
    parameter int IN_WIDTH = 32, // Width coming out of the mixer
    parameter int OUT_WIDTH = 35 // 32 bits + 3 bits of growth for summing 8 values
)(
    input  logic clk,
    input  logic rst_n,
    
    // 8 Parallel Inputs from Mixer
    input  logic signed [IN_WIDTH-1:0] mixed_i_in [NUM_SAMPLES],
    input  logic signed [IN_WIDTH-1:0] mixed_q_in [NUM_SAMPLES],
    input  logic                       mixed_valid_in,
    
    // 1 Decimated Output per clock cycle
    output logic signed [OUT_WIDTH-1:0] filt_i_out,
    output logic signed [OUT_WIDTH-1:0] filt_q_out,
    output logic                        filt_valid_out
);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            filt_i_out <= '0;
            filt_q_out <= '0;
            filt_valid_out <= 1'b0;
        end else begin
            filt_valid_out <= mixed_valid_in;
            
            if (mixed_valid_in) begin
                // Parallel Adder Tree
                // Summing all 8 high-speed samples deletes the high-frequency 
                // noise (Low-Pass Filter) and drops the data rate down to 
                // exactly 1 sample per FPGA clock (Decimation).
                filt_i_out <= mixed_i_in[0] + mixed_i_in[1] + mixed_i_in[2] + mixed_i_in[3] +
                              mixed_i_in[4] + mixed_i_in[5] + mixed_i_in[6] + mixed_i_in[7];
                              
                filt_q_out <= mixed_q_in[0] + mixed_q_in[1] + mixed_q_in[2] + mixed_q_in[3] +
                              mixed_q_in[4] + mixed_q_in[5] + mixed_q_in[6] + mixed_q_in[7];
            end
        end
    end

endmodule