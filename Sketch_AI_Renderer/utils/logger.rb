# frozen_string_literal: true

require 'time'

module SketchAI
  # ============================================================================
  # 日志工具 - 分级日志记录与输出
  #
  # 功能：
  # - 分级日志（DEBUG, INFO, WARN, ERROR, FATAL）
  # - 输出到 SketchUp 日志窗口
  # - 输出到本地日志文件
  # - 日志轮转（按大小或日期）
  # - 性能计时
  # ============================================================================
  class Logger
    # 日志级别
    LEVELS = {
      DEBUG: 0,
      INFO: 1,
      WARN: 2,
      ERROR: 3,
      FATAL: 4
    }.freeze

    LEVEL_COLORS = {
      DEBUG: "\e[36m",  # 青色
      INFO: "\e[32m",   # 绿色
      WARN: "\e[33m",   # 黄色
      ERROR: "\e[31m",  # 红色
      FATAL: "\e[35m"   # 紫色
    }.freeze

    attr_reader :log_dir, :log_file, :min_level, :max_file_size

    # 默认最大日志文件大小（10MB）
    DEFAULT_MAX_FILE_SIZE = 10 * 1024 * 1024

    def initialize(log_dir: nil, min_level: :INFO, max_file_size: DEFAULT_MAX_FILE_SIZE)
      @log_dir = log_dir || default_log_dir
      @min_level = LEVELS[min_level] || LEVELS[:INFO]
      @max_file_size = max_file_size
      @timers = {}

      FileUtils.mkdir_p(@log_dir)
      @log_file = File.join(@log_dir, "sketchai_#{Time.now.strftime('%Y%m%d')}.log")
    end

    # --------------------------------------------------------------------------
    # 日志方法
    # --------------------------------------------------------------------------
    def debug(message, tag: nil)
      log(:DEBUG, message, tag: tag)
    end

    def info(message, tag: nil)
      log(:INFO, message, tag: tag)
    end

    def warn(message, tag: nil)
      log(:WARN, message, tag: tag)
    end

    def error(message, tag: nil)
      log(:ERROR, message, tag: tag)
    end

    def fatal(message, tag: nil)
      log(:FATAL, message, tag: tag)
    end

    # --------------------------------------------------------------------------
    # 性能计时
    # --------------------------------------------------------------------------
    def start_timer(name)
      @timers[name] = Time.now
      debug("计时开始: #{name}", tag: 'TIMER')
    end

    def stop_timer(name)
      return unless @timers[name]

      elapsed = Time.now - @timers[name]
      debug("计时结束: #{name} - #{elapsed.round(3)}s", tag: 'TIMER')
      @timers.delete(name)
      elapsed
    end

    # --------------------------------------------------------------------------
    # 日志块（自动计时）
    # --------------------------------------------------------------------------
    def measure(name, level: :DEBUG)
      start_timer(name)
      result = yield
      elapsed = stop_timer(name)
      send(level.to_s.downcase, "#{name} 完成 (#{elapsed.round(3)}s)", tag: 'PERF')
      result
    rescue => e
      error("#{name} 失败: #{e.message}", tag: 'PERF')
      raise
    end

    # --------------------------------------------------------------------------
    # 日志清理
    # --------------------------------------------------------------------------
    def cleanup(max_days: 7)
      cutoff = Time.now - (max_days * 24 * 60 * 60)
      Dir.glob(File.join(@log_dir, 'sketchai_*.log')).each do |file|
        if File.mtime(file) < cutoff
          File.delete(file)
          info("已删除旧日志: #{File.basename(file)}", tag: 'CLEANUP')
        end
      end
    end

    private

    def default_log_dir
      File.join(ENV['USERPROFILE'] || ENV['HOME'] || '.', 'SketchAI_Renderer', 'logs')
    end

    def log(level, message, tag: nil)
      return if LEVELS[level] < @min_level

      timestamp = Time.now.strftime('%Y-%m-%d %H:%M:%S.%L')
      formatted = format_log_entry(level, message, tag, timestamp)

      # 输出到 SketchUp 日志
      SketchAI.log(formatted) if defined?(Sketchup)

      # 输出到文件
      write_to_file(formatted)

      # 控制台输出（开发调试用）
      puts formatted if ENV['SKETCHAI_DEBUG']
    end

    def format_log_entry(level, message, tag, timestamp)
      prefix = tag ? "[#{tag}] " : ''
      "[#{timestamp}] #{level.to_s.ljust(5)} #{prefix}#{message}"
    end

    def write_to_file(entry)
      # 检查文件大小，超过限制则轮转
      rotate_log if File.exist?(@log_file) && File.size(@log_file) >= @max_file_size

      File.open(@log_file, 'a', encoding: 'UTF-8') do |f|
        f.puts(entry)
      end
    rescue => e
      # 日志写入失败不应影响主程序
      SketchAI.log("日志写入失败: #{e.message}") if defined?(Sketchup)
    end

    def rotate_log
      return unless File.exist?(@log_file)

      timestamp = Time.now.strftime('%H%M%S')
      rotated = File.join(@log_dir, "sketchai_#{Time.now.strftime('%Y%m%d')}_#{timestamp}.log")
      FileUtils.mv(@log_file, rotated)
    end
  end
end
