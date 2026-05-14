# frozen_string_literal: true

require 'fileutils'
require 'securerandom'
require 'base64'
require 'json'

module SketchAI
  # ============================================================================
  # 参考图管理模块 - 上传、权重、排序、缓存、预览
  #
  # 功能：
  # - 支持最多 5 张参考图
  # - 每张参考图可设置权重滑块（0-1）
  # - 支持拖拽排序
  # - 缓存到本地文件夹，重启后保留
  # - 点击缩略图放大预览
  # ============================================================================
  class ReferenceImageManager
    MAX_IMAGES = 5

    attr_reader :cache_dir, :images

    def initialize(cache_dir: nil)
      @cache_dir = cache_dir || File.join(ENV['USERPROFILE'] || ENV['HOME'] || '.', 'SketchAI_Renderer', 'reference_cache')
      @images = []

      FileUtils.mkdir_p(@cache_dir)
      load_cache
    end

    # 添加参考图
    def add(file_path, weight: 0.5)
      return { success: false, message: '最多只能添加 5 张参考图' } if @images.size >= MAX_IMAGES
      return { success: false, message: '文件不存在' } unless File.exist?(file_path)

      # 复制到缓存目录
      ext = File.extname(file_path)
      cached_path = File.join(@cache_dir, "#{SecureRandom.uuid}#{ext}")
      FileUtils.cp(file_path, cached_path)

      img = ReferenceImage.new(
        id: SecureRandom.uuid,
        file_path: cached_path,
        weight: weight.clamp(0.0, 1.0),
        order: @images.size
      )

      @images << img
      save_cache
      { success: true, image: img.to_h }
    end

    # 移除参考图
    def remove(image_id)
      idx = @images.find_index { |img| img.id == image_id }
      return { success: false, message: '图片不存在' } unless idx

      img = @images.delete_at(idx)
      File.delete(img.file_path) if File.exist?(img.file_path)

      # 重新排序
      @images.each_with_index { |img, i| img.order = i }
      save_cache
      { success: true }
    end

    # 更新权重
    def update_weight(image_id, weight)
      img = @images.find { |i| i.id == image_id }
      return { success: false, message: '图片不存在' } unless img

      img.weight = weight.clamp(0.0, 1.0)
      save_cache
      { success: true }
    end

    # 拖拽排序（传入新的 ID 顺序）
    def reorder(image_ids)
      return { success: false, message: '数量不匹配' } if image_ids.size != @images.size

      new_images = image_ids.map { |id| @images.find { |img| img.id == id } }
      return { success: false, message: '存在无效 ID' } if new_images.include?(nil)

      new_images.each_with_index { |img, i| img.order = i }
      @images = new_images
      save_cache
      { success: true }
    end

    # 获取排序后的图片列表
    def sorted_images
      @images.sort_by(&:order)
    end

    # 清空所有参考图
    def clear
      @images.each do |img|
        File.delete(img.file_path) if File.exist?(img.file_path)
      end
      @images = []
      save_cache
    end

    # 转换为 API 请求格式
    def to_api_format
      sorted_images.map do |img|
        {
          image_base64: img.to_base64,
          weight: img.weight
        }
      end
    end

    # 获取所有图片摘要（用于 UI 渲染）
    def to_ui_data
      sorted_images.map do |img|
        {
          id: img.id,
          file_path: img.file_path,
          thumbnail_path: img.thumbnail_path,
          weight: img.weight,
          order: img.order
        }
      end
    end

    private

    def load_cache
      cache_file = File.join(@cache_dir, 'manifest.json')
      return unless File.exist?(cache_file)

      data = JSON.parse(File.read(cache_file, encoding: 'UTF-8'))
      @images = data.map { |h| ReferenceImage.from_h(h) }.select { |img| File.exist?(img.file_path) }
    rescue
      @images = []
    end

    def save_cache
      cache_file = File.join(@cache_dir, 'manifest.json')
      File.write(cache_file, JSON.generate(@images.map(&:to_h)), encoding: 'UTF-8')
    end
  end

  # ============================================================================
  # 参考图数据结构
  # ============================================================================
  class ReferenceImage
    attr_accessor :id, :file_path, :weight, :order, :thumbnail_path

    def initialize(id: nil, file_path:, weight: 0.5, order: 0)
      @id = id || SecureRandom.uuid
      @file_path = file_path
      @weight = weight.clamp(0.0, 1.0)
      @order = order
      @thumbnail_path = nil
    end

    def to_h
      {
        id: @id,
        file_path: @file_path,
        weight: @weight,
        order: @order,
        thumbnail_path: @thumbnail_path
      }
    end

    def self.from_h(hash)
      new(
        id: hash['id'],
        file_path: hash['file_path'],
        weight: hash['weight'] || 0.5,
        order: hash['order'] || 0
      ).tap do |img|
        img.thumbnail_path = hash['thumbnail_path']
      end
    end

    # 转换为 Base64（供 API 调用）
    def to_base64
      return nil unless File.exist?(@file_path)
      Base64.strict_encode64(File.binread(@file_path))
    end
  end
end
