module readout_accumulator_axi #(
    parameter int DATA_WIDTH = 35, // From filter_decimator
    parameter int ACCUM_WIDTH = 48,
    parameter int AXI_TDATA_WIDTH = 64 // 32-bit I + 32-bit Q
)(
    input  logic clk,
    input  logic rst_n,
    
    // Inputs from Filter/Decimator
    input  logic signed [DATA_WIDTH-1:0] filt_i_in,
    input  logic signed [DATA_WIDTH-1:0] filt_q_in,
    input  logic                         filt_valid_in,
    
    // Control
    input  logic readout_trigger,
    input  logic [15:0] integration_length,
    
    // AXI4-Stream Master Output (To tProcessor)
    output logic [AXI_TDATA_WIDTH-1:0] m_axis_feedback_tdata,
    output logic                       m_axis_feedback_tvalid,
    input  logic                       m_axis_feedback_tready // Hardwired to 1 on tProc side
);

    logic signed [ACCUM_WIDTH-1:0] accum_i, accum_q;
    logic [15:0] counter;
    logic accumulating;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            accum_i <= '0;
            accum_q <= '0;
            counter <= '0;
            accumulating <= 1'b0;
            m_axis_feedback_tvalid <= 1'b0;
            m_axis_feedback_tdata <= '0;
        end else begin
            // Default: clear the valid flag so it only pulses for 1 clock cycle
            m_axis_feedback_tvalid <= 1'b0;
            
            if (readout_trigger) begin
                accum_i <= '0;
                accum_q <= '0;
                counter <= '0;
                accumulating <= 1'b1;
            end else if (accumulating && filt_valid_in) begin
                accum_i <= accum_i + filt_i_in;
                accum_q <= accum_q + filt_q_in;
                counter <= counter + 1;
                
                // When integration is done, dump to AXI Stream
                if (counter == integration_length - 1) begin
                    accumulating <= 1'b0;
                    
                    // Truncate the 48-bit accumulator down to 32 bits for AXI packing
                    // (Ensure you slice the correct MSBs based on your expected gain)
                    m_axis_feedback_tdata <= {accum_i[ACCUM_WIDTH-1 -: 32], 
                                              accum_q[ACCUM_WIDTH-1 -: 32]};
                    m_axis_feedback_tvalid <= 1'b1; 
                end
            end
        end
    end
endmodule