module qubic_top #(
    parameter int NUM_SAMPLES      = 8,
    parameter int ADC_WIDTH        = 16,
    parameter int DAC_WIDTH        = 16,
    parameter int PHASE_WIDTH      = 32,
    parameter int AXI_ADDR_WIDTH   = 8,
    parameter int AXI_DATA_WIDTH   = 32,
    parameter int CMD_ADDR_WIDTH   = 12,
    parameter int ENV_ADDR_WIDTH   = 12
)(
    input  logic                        clk,
    input  logic                        rst_n,

    // AXI4-Lite Slow-Path Host Interface
    input  logic [AXI_ADDR_WIDTH-1:0]   s_axil_awaddr,
    input  logic                        s_axil_awvalid,
    output logic                        s_axil_awready,
    input  logic [AXI_DATA_WIDTH-1:0]   s_axil_wdata,
    input  logic [AXI_DATA_WIDTH/8-1:0] s_axil_wstrb,
    input  logic                        s_axil_wvalid,
    output logic                        s_axil_wready,
    output logic [1:0]                  s_axil_bresp,
    output logic                        s_axil_bvalid,
    input  logic                        s_axil_bready,

    input  logic [AXI_ADDR_WIDTH-1:0]   s_axil_araddr,
    input  logic                        s_axil_arvalid,
    output logic                        s_axil_arready,
    output logic [AXI_DATA_WIDTH-1:0]   s_axil_rdata,
    output logic [1:0]                  s_axil_rresp,
    output logic                        s_axil_rvalid,
    input  logic                        s_axil_rready,

    // High-Speed RF-ADC & RF-DAC Streams
    input  logic signed [ADC_WIDTH-1:0] adc_data_in [NUM_SAMPLES],
    input  logic                        adc_valid_in,
    output logic signed [DAC_WIDTH-1:0] dac_data_out,
    output logic                        dac_valid_out
);

    logic                      seq_start, seq_abort, seq_busy, seq_done;
    logic                      auto_fb_en;
    logic [15:0]               cfg_num_shots, shots_completed;
    logic [31:0]               cfg_shot_period;
    logic [CMD_ADDR_WIDTH-1:0] cfg_cmd_count;
    logic signed [31:0]        cfg_state_threshold;
    logic [15:0]               cfg_cooldown_cycles;
    logic [15:0]               cfg_lut_pulse_id_ground, cfg_lut_pulse_id_excited;
    logic [31:0]               cfg_fb_carrier_phase_inc;
    logic [15:0]               cfg_fb_pulse_length;

    logic                      env_wr_en;
    logic [ENV_ADDR_WIDTH-1:0] env_wr_addr;
    logic signed [15:0]        env_wr_i, env_wr_q;

    logic                      cmd_wr_en;
    logic [CMD_ADDR_WIDTH-1:0] cmd_wr_addr;
    logic [127:0]              cmd_wr_data;

    logic                      tx_cmd_valid;
    logic [15:0]               tx_pulse_addr, tx_pulse_length;
    logic [PHASE_WIDTH-1:0]    tx_carrier_phase_inc;
    logic [13:0]               tx_phase_offset;

    logic                      rx_readout_trigger;
    logic [15:0]               rx_integration_length;
    logic [PHASE_WIDTH-1:0]    rx_phase_increment;
    logic [13:0]               rx_phase_offset_unused;

    logic                      qubit_state;
    logic [63:0]               axis_acc_tdata;
    logic                      axis_acc_tvalid;
    logic [31:0]               probe_adc, probe_dlo, probe_dac;
    logic                      probe_valid;

    qubic_slow_path_hoi #(
        .AXI_ADDR_WIDTH(AXI_ADDR_WIDTH),
        .AXI_DATA_WIDTH(AXI_DATA_WIDTH),
        .CMD_ADDR_WIDTH(CMD_ADDR_WIDTH),
        .ENV_ADDR_WIDTH(ENV_ADDR_WIDTH)
    ) u_slow_path_hoi (
        .clk                      (clk),
        .rst_n                    (rst_n),
        .s_axil_awaddr            (s_axil_awaddr),
        .s_axil_awvalid           (s_axil_awvalid),
        .s_axil_awready           (s_axil_awready),
        .s_axil_wdata             (s_axil_wdata),
        .s_axil_wstrb             (s_axil_wstrb),
        .s_axil_wvalid            (s_axil_wvalid),
        .s_axil_wready            (s_axil_wready),
        .s_axil_bresp             (s_axil_bresp),
        .s_axil_bvalid            (s_axil_bvalid),
        .s_axil_bready            (s_axil_bready),
        .s_axil_araddr            (s_axil_araddr),
        .s_axil_arvalid           (s_axil_arvalid),
        .s_axil_arready           (s_axil_arready),
        .s_axil_rdata             (s_axil_rdata),
        .s_axil_rresp             (s_axil_rresp),
        .s_axil_rvalid            (s_axil_rvalid),
        .s_axil_rready            (s_axil_rready),
        .seq_start                (seq_start),
        .seq_abort                (seq_abort),
        .auto_fb_en               (auto_fb_en),
        .cfg_num_shots            (cfg_num_shots),
        .cfg_shot_period          (cfg_shot_period),
        .cfg_cmd_count            (cfg_cmd_count),
        .cfg_state_threshold      (cfg_state_threshold),
        .cfg_cooldown_cycles      (cfg_cooldown_cycles),
        .cfg_lut_pulse_id_ground  (cfg_lut_pulse_id_ground),
        .cfg_lut_pulse_id_excited (cfg_lut_pulse_id_excited),
        .cfg_fb_carrier_phase_inc (cfg_fb_carrier_phase_inc),
        .cfg_fb_pulse_length      (cfg_fb_pulse_length),
        .seq_busy                 (seq_busy),
        .seq_done                 (seq_done),
        .shots_completed          (shots_completed),
        .env_wr_en                (env_wr_en),
        .env_wr_addr              (env_wr_addr),
        .env_wr_i                 (env_wr_i),
        .env_wr_q                 (env_wr_q),
        .cmd_wr_en                (cmd_wr_en),
        .cmd_wr_addr              (cmd_wr_addr),
        .cmd_wr_data              (cmd_wr_data),
        .s_axis_acc_tdata         (axis_acc_tdata),
        .s_axis_acc_tvalid        (axis_acc_tvalid),
        .probe_adc_sample         (probe_adc),
        .probe_dlo_sample         (probe_dlo),
        .probe_dac_sample         (probe_dac),
        .probe_valid              (probe_valid)
    );

    qubic_cmd_sequencer #(
        .CMD_ADDR_WIDTH(CMD_ADDR_WIDTH),
        .PHASE_WIDTH(PHASE_WIDTH)
    ) u_cmd_sequencer (
        .clk                   (clk),
        .rst_n                 (rst_n),
        .seq_start             (seq_start),
        .seq_abort             (seq_abort),
        .cfg_num_shots         (cfg_num_shots),
        .cfg_shot_period       (cfg_shot_period),
        .cfg_cmd_count         (cfg_cmd_count),
        .cmd_wr_en             (cmd_wr_en),
        .cmd_wr_addr           (cmd_wr_addr),
        .cmd_wr_data           (cmd_wr_data),
        .seq_busy              (seq_busy),
        .seq_done              (seq_done),
        .shots_completed       (shots_completed),
        .qubit_state           (qubit_state),
        .tx_cmd_valid          (tx_cmd_valid),
        .tx_pulse_addr         (tx_pulse_addr),
        .tx_pulse_length       (tx_pulse_length),
        .tx_carrier_phase_inc  (tx_carrier_phase_inc),
        .tx_phase_offset       (tx_phase_offset),
        .rx_readout_trigger    (rx_readout_trigger),
        .rx_integration_length (rx_integration_length),
        .rx_phase_increment    (rx_phase_increment),
        .rx_phase_offset       (rx_phase_offset_unused)
    );

    quantum_fast_path #(
        .NUM_SAMPLES(NUM_SAMPLES),
        .ADC_WIDTH(ADC_WIDTH),
        .DAC_WIDTH(DAC_WIDTH),
        .PHASE_WIDTH(PHASE_WIDTH),
        .ENV_ADDR_WIDTH(ENV_ADDR_WIDTH)
    ) u_fast_path (
        .clk                      (clk),
        .rst_n                    (rst_n),
        .adc_data_in              (adc_data_in),
        .adc_valid_in             (adc_valid_in),
        .dac_data_out             (dac_data_out),
        .dac_valid_out            (dac_valid_out),
        .auto_fb_en               (auto_fb_en),
        .cfg_state_threshold      (cfg_state_threshold),
        .cfg_lut_pulse_id_ground  (cfg_lut_pulse_id_ground),
        .cfg_lut_pulse_id_excited (cfg_lut_pulse_id_excited),
        .cfg_cooldown_cycles      (cfg_cooldown_cycles),
        .cfg_fb_carrier_phase_inc (cfg_fb_carrier_phase_inc),
        .cfg_fb_pulse_length      (cfg_fb_pulse_length),
        .env_wr_en                (env_wr_en),
        .env_wr_addr              (env_wr_addr),
        .env_wr_i                 (env_wr_i),
        .env_wr_q                 (env_wr_q),
        .seq_tx_valid             (tx_cmd_valid),
        .seq_tx_pulse_addr        (tx_pulse_addr),
        .seq_tx_pulse_length      (tx_pulse_length),
        .seq_tx_carrier_phase_inc (tx_carrier_phase_inc),
        .seq_tx_phase_offset      (tx_phase_offset),
        .readout_trigger          (rx_readout_trigger),
        .cfg_integration_length   (rx_integration_length),
        .cfg_rx_phase_increment   (rx_phase_increment),
        .qubit_state_out          (qubit_state),
        .m_axis_acc_tdata         (axis_acc_tdata),
        .m_axis_acc_tvalid        (axis_acc_tvalid),
        .probe_adc_sample         (probe_adc),
        .probe_dlo_sample         (probe_dlo),
        .probe_dac_sample         (probe_dac),
        .probe_valid              (probe_valid)
    );

endmodule