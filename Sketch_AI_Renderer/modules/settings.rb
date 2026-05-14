# frozen_string_literal: true

require 'json'
require 'fileutils'

module SketchAI
  # ============================================================================
  # 设置模块 - 用户偏好设置管理
  #
  # 功能：
  # - 加载/保存用户设置
  # - 提供默认配置
  # - 配置验证与修复
  # - 支持重置为默认值
  # ============================================================================
  class Settings
    attr_reader :config_store, :settings

    def self.default_output_dir
      File.join(ENV['USERPROFILE'] || ENV['HOME'] || '.', 'SketchAI_Renderer', 'outputs')
    end

    # 默认设置
    DEFAULTS = {
      default_resolution: '1024x1024',
      lock_aspect_ratio: true,
      aspect_ratio: '1:1',
      output_directory: default_output_dir,
      auto_capture: false,
      auto_update_preview: true,
      prompt_history_count: 10,
      request_timeout: 30,
      theme: 'system',
      language: 'zh-CN',
      reference_cache_size: 100, # MB
      max_history_records: 50
    }.freeze

    def initialize(config_store:)
      @config_store = config_store
      @settings = load_settings
      auto_fix
    end

    # --------------------------------------------------------------------------
    # 获取设置值
    # --------------------------------------------------------------------------
    def [](key)
      @settings[key.to_sym] || DEFAULTS[key.to_sym]
    end

    def get(key)
      self[key]
    end

    # --------------------------------------------------------------------------
    # 设置值
    # --------------------------------------------------------------------------
    def []=(key, value)
      @settings[key.to_sym] = value
      save
    end

    def set(key, value)
      self[key] = value
    end

    # --------------------------------------------------------------------------
    # 批量更新
    # --------------------------------------------------------------------------
    def update(attrs)
      attrs.each { |k, v| @settings[k.to_sym] = v }
      auto_fix
      save
    end

    # --------------------------------------------------------------------------
    # 重置为默认值
    # --------------------------------------------------------------------------
    def reset_to_defaults
      @settings = DEFAULTS.dup
      save
    end

    # --------------------------------------------------------------------------
    # 获取所有设置（含默认值）
    # --------------------------------------------------------------------------
    def to_h
      DEFAULTS.merge(@settings)
    end

    # --------------------------------------------------------------------------
    # 验证设置有效性
    # --------------------------------------------------------------------------
    def validate
      errors = []

      # 验证分辨率格式
      resolution = self[:default_resolution]
      unless resolution.to_s.match?(/^\d+x\d+$/)
        errors << "分辨率格式无效: #{resolution}，应为 宽x高 格式"
      end

      # 验证输出目录
      output_dir = self[:output_directory].to_s.strip
      if output_dir.empty?
        errors << '输出目录不能为空'
      elsif !File.directory?(File.dirname(output_dir))
        errors << "输出目录路径无效: #{output_dir}"
      end

      # 验证历史记录数
      history_count = self[:prompt_history_count]
      unless history_count.is_a?(Integer) && history_count > 0 && history_count <= 100
        errors << "历史记录数量应在 1-100 之间"
      end

      timeout = self[:request_timeout]
      if timeout && (!timeout.is_a?(Integer) || timeout <= 0)
        errors << '超时时间必须为正整数'
      end

      errors
    end

    # --------------------------------------------------------------------------
    # 自动修复损坏的配置
    # --------------------------------------------------------------------------
    def auto_fix
      errors = validate
      return true if errors.empty?

      # 重置无效的设置项
      errors.each do |error|
        if error.include?('分辨率')
          @settings[:default_resolution] = DEFAULTS[:default_resolution]
        elsif error.include?('输出目录')
          @settings[:output_directory] = DEFAULTS[:output_directory]
        elsif error.include?('历史记录')
          @settings[:prompt_history_count] = DEFAULTS[:prompt_history_count]
        elsif error.include?('超时时间')
          @settings[:request_timeout] = 30
        end
      end

      save
      true
    end

    private

    # 加载设置
    def load_settings
      begin
        path = @config_store.settings_path
        return DEFAULTS.dup unless File.exist?(path)

        data = @config_store.load_json(path)
        return DEFAULTS.dup unless data

        # 合并默认值，确保所有键都存在
        DEFAULTS.merge(data.transform_keys(&:to_sym))
      rescue => e
        SketchAI.log("设置加载失败: #{e.message}") if defined?(Sketchup)
        DEFAULTS.dup
      end
    end

    # 保存设置
    def save
      begin
        path = @config_store.settings_path
        @config_store.save_json(to_h, path)
      rescue => e
        SketchAI.log("设置保存失败: #{e.message}") if defined?(Sketchup)
      end
    end
  end
end
