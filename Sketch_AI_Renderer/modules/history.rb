# frozen_string_literal: true

require 'json'
require 'fileutils'
require 'time'
require 'securerandom'

module SketchAI
  # ============================================================================
  # 历史记录管理模块 - 存储、搜索、筛选、重新生成
  #
  # 功能：
  # - 每条记录包含：提示词、参考图、输出图、时间、状态
  # - 缩略图网格显示
  # - 按日期/提示词搜索筛选
  # - 一键重新生成
  # - 删除记录（含输出文件）
  # ============================================================================
  class HistoryManager
    MAX_RECORDS = 50

    attr_reader :history_dir

    def initialize(history_dir: nil)
      @history_dir = normalize_path(history_dir || File.join(ENV['USERPROFILE'] || ENV['HOME'] || '.', 'SketchAI_Renderer', 'history'))
      FileUtils.mkdir_p(@history_dir)
    end

    # 添加记录
    def add(record)
      path = record_path(record.id)
      File.write(path, JSON.pretty_generate(record.to_h), encoding: 'UTF-8')
      cleanup
    end

    # 获取所有记录（按时间倒序）
    def all
      records = Dir.glob(File.join(@history_dir, '*.json')).map do |path|
        begin
          HistoryRecord.from_h(JSON.parse(File.read(path, encoding: 'UTF-8')))
        rescue StandardError => e
          SketchAI.log("[History] load record failed #{path}: #{e.message}") if defined?(SketchAI)
          nil
        end
      end.compact

      records.sort_by { |r| Time.parse(r.timestamp) }.reverse
    end

    # 搜索记录（按提示词关键词）
    def search(keyword)
      return all if keyword.to_s.strip.empty?
      all.select { |r| r.prompt.include?(keyword.strip) }
    end

    # 按日期筛选
    def filter_by_date(date_str)
      # date_str 格式：YYYY-MM-DD
      all.select { |r| r.timestamp.start_with?(date_str) }
    end

    # 按状态筛选
    def filter_by_status(status)
      all.select { |r| r.status == status }
    end

    # 删除记录
    def delete(record_id)
      path = record_path(record_id)
      record = load(record_id)

      # 删除输出文件和缩略图
      if record
        File.delete(record.output_path) if record.output_path && File.exist?(record.output_path)
        File.delete(record.thumbnail_path) if record.thumbnail_path && File.exist?(record.thumbnail_path)
      end

      File.delete(path) if File.exist?(path)
    end

    # 获取单条记录
    def get(record_id)
      load(record_id)
    end

    # 清理旧记录（保留最近 N 条）
    def cleanup(max_count: MAX_RECORDS)
      records = all
      return if records.size <= max_count

      records[max_count..-1].each { |r| delete(r.id) }
    end

    # 获取统计信息
    def stats
      records = all
      {
        total: records.size,
        success: records.count { |r| r.status == 'success' },
        failed: records.count { |r| r.status == 'failed' },
        latest: records.first&.timestamp
      }
    end

    private

    def normalize_path(path)
      File.expand_path(path.to_s).tr('\\', '/')
    end

    def record_path(id)
      File.join(@history_dir, "#{id}.json")
    end

    def load(id)
      path = record_path(id)
      return nil unless File.exist?(path)
      HistoryRecord.from_h(JSON.parse(File.read(path, encoding: 'UTF-8')))
    rescue StandardError => e
      SketchAI.log("[History] load failed #{path}: #{e.message}") if defined?(SketchAI)
      nil
    end
  end

  # ============================================================================
  # 历史记录数据结构
  # ============================================================================
  class HistoryRecord
    attr_accessor :id, :timestamp, :prompt, :reference_images,
                  :output_path, :thumbnail_path, :resolution,
                  :status, :error_message, :parameters

    def initialize(prompt:, output_path: nil, resolution: '1024x1024',
                   reference_images: [], parameters: {})
      @id = SecureRandom.uuid
      @timestamp = Time.now.iso8601
      @prompt = prompt
      @reference_images = reference_images.map { |img| img.is_a?(Hash) ? img : img.to_h }
      @output_path = output_path
      @thumbnail_path = nil
      @resolution = resolution
      @status = 'pending'
      @error_message = nil
      @parameters = parameters
    end

    def mark_success(output_path)
      @output_path = output_path
      @status = 'success'
      @thumbnail_path = generate_thumbnail_path
    end

    def mark_failed(error_message)
      @status = 'failed'
      @error_message = error_message
    end

    def generate_thumbnail_path
      return nil unless @output_path
      return @output_path if @output_path.to_s.start_with?('http://', 'https://', 'data:image/')

      dir = File.dirname(@output_path)
      basename = File.basename(@output_path, '.*')
      File.join(dir, "#{basename}_thumb.jpg")
    end

    def to_h
      {
        id: @id,
        timestamp: @timestamp,
        prompt: @prompt,
        reference_images: @reference_images,
        output_path: @output_path,
        thumbnail_path: @thumbnail_path,
        resolution: @resolution,
        status: @status,
        error_message: @error_message,
        parameters: @parameters
      }
    end

    def self.from_h(hash)
      record = new(
        prompt: hash['prompt'],
        output_path: hash['output_path'],
        resolution: hash['resolution'] || '1024x1024',
        reference_images: hash['reference_images'] || [],
        parameters: hash['parameters'] || {}
      )
      record.id = hash['id']
      record.timestamp = hash['timestamp']
      record.thumbnail_path = hash['thumbnail_path']
      record.status = hash['status'] || 'pending'
      record.error_message = hash['error_message']
      record
    end
  end
end
