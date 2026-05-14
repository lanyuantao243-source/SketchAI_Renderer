# frozen_string_literal: true

require 'fileutils'
require 'digest'
require 'time'
require 'securerandom'
require 'securerandom'

module SketchAI
  # ============================================================================
  # 文件帮助工具 - 常用文件操作封装
  #
  # 功能：
  # - 安全写入文件（自动创建目录）
  # - 文件读取（支持编码指定）
  # - 图片文件验证
  # - 文件大小格式化
  # - 临时文件管理
  # - 目录清理
  # ============================================================================
  module FileHelper
    class << self
      # --------------------------------------------------------------------------
      # 文件读写
      # --------------------------------------------------------------------------

      # 安全写入文件（自动创建父目录）
      def safe_write(filepath, content, encoding: 'UTF-8')
        dir = File.dirname(filepath)
        FileUtils.mkdir_p(dir) unless File.directory?(dir)
        File.write(filepath, content, encoding: encoding)
        true
      rescue => e
        warn "文件写入失败: #{filepath} - #{e.message}"
        false
      end

      # 安全读取文件
      def safe_read(filepath, encoding: 'UTF-8')
        return nil unless File.exist?(filepath)
        File.read(filepath, encoding: encoding)
      rescue => e
        warn "文件读取失败: #{filepath} - #{e.message}"
        nil
      end

      # 读取二进制文件
      def read_binary(filepath)
        return nil unless File.exist?(filepath)
        File.binread(filepath)
      rescue => e
        warn "二进制文件读取失败: #{filepath} - #{e.message}"
        nil
      end

      # --------------------------------------------------------------------------
      # 图片相关
      # --------------------------------------------------------------------------

      # 验证是否为有效的图片文件
      def valid_image?(filepath)
        return false unless File.exist?(filepath)

        # 检查扩展名
        valid_extensions = %w[.jpg .jpeg .png .gif .bmp .webp .tiff .tif]
        return false unless valid_extensions.include?(File.extname(filepath).downcase)

        # 检查文件魔数（前几个字节）
        magic_bytes = File.open(filepath, 'rb') { |f| f.read(8) }
        return false if magic_bytes.bytesize < 2

        # PNG: 89 50 4E 47
        return true if magic_bytes[0, 4] == "\x89PNG"
        # JPEG: FF D8 FF
        return true if magic_bytes[0, 3] == "\xFF\xD8\xFF"
        # GIF: 47 49 46
        return true if magic_bytes[0, 3] == "GIF"
        # BMP: 42 4D
        return true if magic_bytes[0, 2] == "BM"
        # WebP: 52 49 46 46 ... 57 45 42 50
        return true if magic_bytes[0, 4] == "RIFF" && File.open(filepath, 'rb') { |f| f.read(12)[8, 4] == "WEBP" }

        false
      rescue
        false
      end

      # 获取图片尺寸（简单实现，读取文件头）
      def image_dimensions(filepath)
        return nil unless valid_image?(filepath)

        data = File.binread(filepath)

        case File.extname(filepath).downcase
        when '.png'
          parse_png_size(data)
        when '.jpg', '.jpeg'
          parse_jpeg_size(data)
        else
          nil
        end
      rescue
        nil
      end

      # --------------------------------------------------------------------------
      # 文件大小
      # --------------------------------------------------------------------------

      # 格式化文件大小
      def format_size(bytes)
        return '0 B' if bytes.nil? || bytes == 0

        units = %w[B KB MB GB TB]
        size = bytes.to_f
        unit_index = 0

        while size >= 1024 && unit_index < units.size - 1
          size /= 1024.0
          unit_index += 1
        end

        "#{size.round(2)} #{units[unit_index]}"
      end

      # 获取文件大小
      def file_size(filepath)
        return nil unless File.exist?(filepath)
        File.size(filepath)
      rescue
        nil
      end

      # --------------------------------------------------------------------------
      # 临时文件
      # --------------------------------------------------------------------------

      # 创建临时文件（自动清理）
      def with_temp_file(prefix: 'sketchai_', suffix: '.tmp', dir: nil)
        temp_dir = dir || Dir.tmpdir
        filepath = File.join(temp_dir, "#{prefix}#{Time.now.to_i}_#{SecureRandom.hex(4)}#{suffix}")
        
        begin
          yield(filepath)
        ensure
          File.delete(filepath) if File.exist?(filepath)
        end
      end

      # --------------------------------------------------------------------------
      # 目录操作
      # --------------------------------------------------------------------------

      # 清理目录（删除所有文件）
      def clean_directory(dir_path, keep_dirs: false)
        return unless File.directory?(dir_path)

        if keep_dirs
          Dir.glob(File.join(dir_path, '*')).each do |file|
            File.delete(file) if File.file?(file)
          end
        else
          FileUtils.rm_rf(dir_path)
          FileUtils.mkdir_p(dir_path)
        end
      end

      # 获取目录大小
      def directory_size(dir_path)
        return 0 unless File.directory?(dir_path)

        total = 0
        Dir.glob(File.join(dir_path, '**', '*')).each do |file|
          total += File.size(file) if File.file?(file)
        end
        total
      end

      # --------------------------------------------------------------------------
      # 文件哈希
      # --------------------------------------------------------------------------

      # 计算文件 MD5
      def file_md5(filepath)
        return nil unless File.exist?(filepath)
        Digest::MD5.file(filepath).hexdigest
      rescue
        nil
      end

      # 计算文件 SHA256
      def file_sha256(filepath)
        return nil unless File.exist?(filepath)
        Digest::SHA256.file(filepath).hexdigest
      rescue
        nil
      end

      private

      def parse_png_size(data)
        # PNG IHDR chunk 包含宽高
        if data.include?('IHDR')
          idx = data.index('IHDR')
          width = data[idx + 4, 4].unpack('N')[0]
          height = data[idx + 8, 4].unpack('N')[0]
          { width: width, height: height }
        end
      end

      def parse_jpeg_size(data)
        # 简化的 JPEG 尺寸解析
        idx = 2
        while idx < data.bytesize
          marker = data[idx, 2]
          idx += 2

          # SOF0-SOF3 包含尺寸信息
          if marker && marker[0] == 0xFF && (0xC0..0xC3).include?(marker[1].ord)
            length = data[idx, 2].unpack('n')[0]
            height = data[idx + 2, 2].unpack('n')[0]
            width = data[idx + 4, 2].unpack('n')[0]
            return { width: width, height: height }
          end

          # 跳过当前段
          if marker && marker[0] == 0xFF
            length = data[idx, 2].unpack('n')[0]
            idx += length
          else
            break
          end
        end
        nil
      end
    end
  end
end
