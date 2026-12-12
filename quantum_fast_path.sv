module quantum_fast_path #(
    parameter int NUM_SAMPLES      = 8,
    parameter int ADC_WIDTH        = 16,
    parameter int DAC_WIDTH        = 16,
    parameter int PHASE_WIDTH      = 32,
    parameter int MIXED_WIDTH      = 32,
    parameter int FILT_WIDTH       = 35,
    parameter int AXI_TDATA_WIDTH  = 64,
    parameter int PULSE_ADDR_WIDTH = 16,
    parameter int ENV_ADDR_WIDTH   = 12
)(
    input  logic                        clk,
    input  logic                        rst_n,

    // 1. High-Speed ADC & DAC Interfaces
    input  logic signed [ADC_WIDTH-1:0] adc_data_in [NUM_SAMPLES],
    input  logic                        adc_valid_in,
    output logic signed [DAC_WIDTH-1:0] dac_data_out,
    output logic                        dac_valid_out,

    // 2. Slow-Path QEC Feedback Configuration
    input  logic                        auto_fb_en,
    input  logic signed [31:0]          cfg_state_threshold,
    input  logic [PULSE_ADDR_WIDTH-1:0] cfg_lut_pulse_id_ground,
    input  logic [PULSE_ADDR_WIDTH-1:0] cfg_lut_pulse_id_excited,
    input  logic [15:0]                 cfg_cooldown_cycles,
    input  logic [PHASE_WIDTH-1:0]      cfg_fb_carrier_phase_inc,
    input  logic [15:0]                 cfg_fb_pulse_length,

    // 3. Slow-Path Envelope BRAM Write Port
    input  logic                        env_wr_en,
    input  logic [ENV_ADDR_WIDTH-1:0]   env_wr_addr,
    input  logic signed [DAC_WIDTH-1:0] env_wr_i,
    input  logic signed [DAC_WIDTH-1:0] env_wr_q,

    // 4. Slow-Path Command Sequencer Interfaces
    input  logic                        seq_tx_valid,
    input  logic [PULSE_ADDR_WIDTH-1:0] seq_tx_pulse_addr,
    input  logic [15:0]                 seq_tx_pulse_length,
    input  logic [PHASE_WIDTH-1:0]      seq_tx_carrier_phase_inc,
    input  logic [13:0]                 seq_tx_phase_offset,

    input  logic                        readout_trigger,
    input  logic [15:0]                 cfg_integration_length,
    input  logic [PHASE_WIDTH-1:0]      cfg_rx_phase_increment,

    // 5. Status & Buffer Taps Back to Slow-Path HOI
    output logic                        qubit_state_out,
    output logic [AXI_TDATA_WIDTH-1:0]  m_axis_acc_tdata,
    output logic                        m_axis_acc_tvalid,
    output logic [31:0]                 probe_adc_sample,
    output logic [31:0]                 probe_dlo_sample,
    output logic [31:0]                 probe_dac_sample,
    output logic                        probe_valid
);

    logic signed [MIXED_WIDTH-1:0] mixed_i [NUM_SAMPLES];
    logic signed [MIXED_WIDTH-1:0] mixed_q [NUM_SAMPLES];
    logic                          mixed_valid;

    logic signed [FILT_WIDTH-1:0]  filt_i;
    logic signed [FILT_WIDTH-1:0]  filt_q;
    logic                          filt_valid;

    logic [AXI_TDATA_WIDTH-1:0]    axis_feedback_tdata;
    logic                          axis_feedback_tvalid;
    logic                          axis_feedback_tready;

    logic                          raw_trigger_correction;
    logic                          gated_trigger_correction;
    logic                          qubit_state;

    logic                          fsm_sg_valid;
    logic [PULSE_ADDR_WIDTH-1:0]   fsm_sg_addr;
    logic                          sg_ready;

    assign gated_trigger_correction = raw_trigger_correction && auto_fb_en;
    assign qubit_state_out          = qubit_state;
    assign m_axis_acc_tdata         = axis_feedback_tdata;
    assign m_axis_acc_tvalid        = axis_feedback_tvalid;

    assign probe_adc_sample = {adc_data_in[1], adc_data_in[0]};
    assign probe_dlo_sample = {filt_i[34:19], filt_q[34:19]};
    assign probe_dac_sample = {{16{dac_data_out[15]}}, dac_data_out};
    assign probe_valid      = adc_valid_in;

    // Stage 1: Parallel DDC
    parallel_dds_mixer #(
        .NUM_SAMPLES(NUM_SAMPLES),
        .ADC_WIDTH(ADC_WIDTH),
        .PHASE_WIDTH(PHASE_WIDTH)
    ) u_dds_mixer (
        .clk             (clk),
        .rst_n           (rst_n),
        .phase_increment (cfg_rx_phase_increment),
        .adc_data_in     (adc_data_in),
        .adc_valid_in    (adc_valid_in),
        .mixed_i_out     (mixed_i),
        .mixed_q_out     (mixed_q),
        .mixed_valid_out (mixed_valid)
    );

    // Stage 2: Boxcar Filter & Decimator
    filter_decimator #(
        .NUM_SAMPLES(NUM_SAMPLES),
        .IN_WIDTH(MIXED_WIDTH),
        .OUT_WIDTH(FILT_WIDTH)
    ) u_filter_decimator (
        .clk            (clk),
        .rst_n          (rst_n),
        .mixed_i_in     (mixed_i),
        .mixed_q_in     (mixed_q),
        .mixed_valid_in (mixed_valid),
        .filt_i_out     (filt_i),
        .filt_q_out     (filt_q),
        .filt_valid_out (filt_valid)
    );

    // Stage 3: Syndrome Readout Accumulator
    readout_accumulator_axi #(
        .DATA_WIDTH(FILT_WIDTH),
        .ACCUM_WIDTH(48),
        .AXI_TDATA_WIDTH(AXI_TDATA_WIDTH)
    ) u_accumulator (
        .clk                    (clk),
        .rst_n                  (rst_n),
        .filt_i_in              (filt_i),
        .filt_q_in              (filt_q),
        .filt_valid_in          (filt_valid),
        .readout_trigger        (readout_trigger),
        .integration_length     (cfg_integration_length),
        .m_axis_feedback_tdata  (axis_feedback_tdata),
        .m_axis_feedback_tvalid (axis_feedback_tvalid),
        .m_axis_feedback_tready (axis_feedback_tready)
    );

    // Stage 4: Syndrome State Classifier
    tprocessor_feedback_rx #(
        .AXI_TDATA_WIDTH(AXI_TDATA_WIDTH)
    ) u_classifier (
        .clk                    (clk),
        .rst_n                  (rst_n),
        .state_threshold        (cfg_state_threshold),
        .s_axis_feedback_tdata  (axis_feedback_tdata),
        .s_axis_feedback_tvalid (axis_feedback_tvalid),
        .s_axis_feedback_tready (axis_feedback_tready),
        .trigger_correction     (raw_trigger_correction),
        .qubit_state            (qubit_state)
    );

    // Stage 5: Fast Feedback FSM
    fast_feedback_fsm #(
        .PULSE_ADDR_WIDTH(PULSE_ADDR_WIDTH)
    ) u_fsm (
        .clk                  (clk),
        .rst_n                (rst_n),
        .trigger_correction   (gated_trigger_correction),
        .qubit_state          (qubit_state),
        .lut_pulse_id_ground  (cfg_lut_pulse_id_ground),
        .lut_pulse_id_excited (cfg_lut_pulse_id_excited),
        .cooldown_cycles      (cfg_cooldown_cycles),
        .sg_instruction_valid (fsm_sg_valid),
        .sg_pulse_addr        (fsm_sg_addr),
        .sg_ready             (sg_ready)
    );

    // 2-to-1 Arbiter: QEC Recovery Pulse (Priority) vs. Sequencer Scheduled Pulse
    wire                        mux_sg_valid  = fsm_sg_valid ? 1'b1                     : seq_tx_valid;
    wire [PULSE_ADDR_WIDTH-1:0] mux_sg_addr   = fsm_sg_valid ? fsm_sg_addr              : seq_tx_pulse_addr;
    wire [15:0]                 mux_sg_length = fsm_sg_valid ? cfg_fb_pulse_length      : seq_tx_pulse_length;
    wire [PHASE_WIDTH-1:0]      mux_sg_freq   = fsm_sg_valid ? cfg_fb_carrier_phase_inc : seq_tx_carrier_phase_inc;
    wire [13:0]                 mux_sg_phase  = fsm_sg_valid ? 14'd0                    : seq_tx_phase_offset;

    // Stage 6: Signal Generator
    signal_generator #(
        .PULSE_ADDR_WIDTH(PULSE_ADDR_WIDTH),
        .ENV_ADDR_WIDTH(ENV_ADDR_WIDTH),
        .DAC_WIDTH(DAC_WIDTH),
        .PHASE_WIDTH(PHASE_WIDTH)
    ) u_signal_generator (
        .clk                   (clk),
        .rst_n                 (rst_n),
        .sg_instruction_valid  (mux_sg_valid),
        .sg_pulse_addr         (mux_sg_addr),
        .sg_ready              (sg_ready),
        .env_wr_en             (env_wr_en),
        .env_wr_addr           (env_wr_addr),
        .env_wr_i              (env_wr_i),
        .env_wr_q              (env_wr_q),
        .cfg_carrier_phase_inc (mux_sg_freq),
        .cfg_phase_offset      (mux_sg_phase),
        .cfg_pulse_length      (mux_sg_length),
        .dac_data_out          (dac_data_out),
        .dac_valid_out         (dac_valid_out)
    );

endmodule