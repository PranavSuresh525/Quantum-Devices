module parallel_dds_mixer #(
    parameter int NUM_SAMPLES = 8,  // Number of parallel samples from ADC per clock
    parameter int ADC_WIDTH   = 16,
    parameter int PHASE_WIDTH = 32
)(
    input  logic clk,
    input  logic rst_n,
    
    // NCO Frequency Control (set by the slow-path AXI bus before the run)
    input  logic [PHASE_WIDTH-1:0] phase_increment, 
    
    // 1. High-Speed Parallel ADC Input
    // SV allows unpacked arrays in ports, making parallel data much easier to read
    input  logic signed [ADC_WIDTH-1:0] adc_data_in [NUM_SAMPLES],
    input  logic                        adc_valid_in,
    
    // 2. Parallel Mixed Output (To FIR Filter)
    output logic signed [ADC_WIDTH*2-1:0] mixed_i_out [NUM_SAMPLES],
    output logic signed [ADC_WIDTH*2-1:0] mixed_q_out [NUM_SAMPLES],
    output logic                          mixed_valid_out
);

    // =========================================================================
    // Stage 1: Parallel Phase Accumulator
    // =========================================================================
    logic [PHASE_WIDTH-1:0] base_phase;
    logic [PHASE_WIDTH-1:0] parallel_phases [NUM_SAMPLES];

    // The base phase jumps forward by 8 steps every clock cycle
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            base_phase <= '0;
        end else if (adc_valid_in) begin
            base_phase <= base_phase + (phase_increment * NUM_SAMPLES);
        end
    end

    // Calculate the individual phases for all 8 samples combinationally
    always_comb begin
        for (int i = 0; i < NUM_SAMPLES; i++) begin
            parallel_phases[i] = base_phase + (phase_increment * i);
        end
    end

    // =========================================================================
    // Stage 2: Sine/Cosine LUT and Mixing (Pipelined)
    // =========================================================================
    logic signed [ADC_WIDTH-1:0] lo_i [NUM_SAMPLES];
    logic signed [ADC_WIDTH-1:0] lo_q [NUM_SAMPLES];
    
    // Assuming a parameterized LUT module exists for the NCO
    // We use a generate for-loop to instantiate 8 LUTs in parallel
    genvar g;
    generate
        for (g = 0; g < NUM_SAMPLES; g++) begin : gen_sincos_lut
            // Takes the top bits of the phase to look up the Sine/Cosine value
            sincos_lut #(
                .PHASE_WIDTH(12), // Truncate 32-bit phase to 12-bit for LUT
                .DATA_WIDTH(ADC_WIDTH)
            ) u_lut (
                .clk(clk),
                .phase_in(parallel_phases[g][PHASE_WIDTH-1 -: 12]),
                .cos_out(lo_i[g]),
                .sin_out(lo_q[g])
            );
        end
    endgenerate

    // Pipeline registers to hold ADC data while LUT computes (assuming 1 cycle LUT delay)
    logic signed [ADC_WIDTH-1:0] adc_data_delay [NUM_SAMPLES];
    logic                        valid_delay;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_delay <= 1'b0;
            mixed_valid_out <= 1'b0;
            for (int i = 0; i < NUM_SAMPLES; i++) begin
                mixed_i_out[i] <= '0;
                mixed_q_out[i] <= '0;
                adc_data_delay[i] <= '0;
            end
        end else begin
            // Shift valid signals
            valid_delay <= adc_valid_in;
            mixed_valid_out <= valid_delay;
            
            // Multiply step (Digital IQ Mixing)
            for (int i = 0; i < NUM_SAMPLES; i++) begin
                // Delay incoming ADC data to align with LUT output
                adc_data_delay[i] <= adc_data_in[i];
                
                // Mix (Multiply) and register the output
                if (valid_delay) begin
                    mixed_i_out[i] <= adc_data_delay[i] * lo_i[i];
                    mixed_q_out[i] <= adc_data_delay[i] * lo_q[i]; // Remember the minus sign if doing complex math, but straightforward mult is fine for basic downconversion
                end
            end
        end
    end

endmodule