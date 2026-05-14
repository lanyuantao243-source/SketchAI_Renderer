# frozen_string_literal: true

require 'openssl'
require 'base64'
require 'digest'

module SketchAI
  # ============================================================================
  # 加密工具类 - 提供敏感信息加密/解密和完整性校验
  #
  # 设计选择：AES-256-CBC
  # - Ruby 标准库 OpenSSL 原生支持，无需无额外依赖
  # - 256 位密钥强度足够本地存储场景
  # - CBC 模式配合随机 IV，相同明文每次加密结果不同
  #
  # 密钥派生：PBKDF2-HMAC-SHA256
  # - 基于机器特征生成固定 salt，确保同一台机器重启后可解密
  # - 不同机器派生不同密钥，防止配置文件被复制到其他电脑使用
  # ============================================================================
  module Encryption
    ALGORITHM       = 'aes-256-cbc'
    KEY_LENGTH      = 32          # AES-256 需要 32 字节密钥
    IV_LENGTH       = 16          # CBC 模式固定 16 字节 IV
    PBKDF2_ITERATIONS = 10_000    # 密钥派生迭代次数
    HMAC_ALGORITHM  = 'SHA256'

    # 密钥派生用的固定盐前缀（与机器特征组合后生成最终 salt）
    KEY_SALT_PREFIX = 'SketchAI_Local_Encryption_v1'

    class << self
      # ========================================================================
      # 公开 API：加密 / 解密
      # ========================================================================

      # 加密明文，返回 Base64 编码的密文
      # 格式：Base64(IV + 密文)
      def encrypt(plaintext)
        key = derive_key
        iv  = random_iv

        cipher = OpenSSL::Cipher.new(ALGORITHM)
        cipher.encrypt
        cipher.key = key
        cipher.iv  = iv

        encrypted = cipher.update(plaintext.encode('UTF-8')) + cipher.final
        Base64.strict_encode64(iv + encrypted)
      rescue => e
        raise EncryptionError, "加密失败: #{e.message}"
      end

      # 解密 Base64 编码的密文，返回原始明文
      def decrypt(encrypted_base64)
        key = derive_key
        raw = Base64.strict_decode64(encrypted_base64)

        raise EncryptionError, '密文格式无效' if raw.bytesize < IV_LENGTH + 1

        iv  = raw[0, IV_LENGTH]
        ciphertext = raw[IV_LENGTH..-1]

        decipher = OpenSSL::Cipher.new(ALGORITHM)
        decipher.decrypt
        decipher.key = key
        decipher.iv  = iv

        decipher.update(ciphertext) + decipher.final
      rescue OpenSSL::Cipher::CipherError, ArgumentError
        raise EncryptionError, '解密失败：密钥不匹配或数据已损坏'
      rescue => e
        raise EncryptionError, "解密失败: #{e.message}"
      end

      # ========================================================================
      # 公开 API：HMAC 签名与验证（防篡改）
      # ========================================================================

      # 生成 HMAC-SHA256 签名
      def sign(data)
        key = derive_key
        OpenSSL::HMAC.hexdigest(HMAC_ALGORITHM, key, data.to_s)
      end

      # 验证 HMAC 签名（常量时间比较，防止时序攻击）
      def verify(data, signature)
        expected = sign(data)
        secure_compare(expected, signature)
      end

      # ========================================================================
      # 公开 API：便捷封装（加密 + 签名一步完成）
      # ========================================================================

      # 加密并附加签名，返回 { encrypted: "...", signature: "..." }
      def encrypt_with_signature(plaintext)
        encrypted = encrypt(plaintext)
        signature = sign(encrypted)
        { encrypted: encrypted, signature: signature }
      end

      # 验证签名并解密
      def decrypt_with_signature(payload)
        encrypted = payload[:encrypted] || payload['encrypted']
        signature = payload[:signature] || payload['signature']

        raise EncryptionError, '缺少签名' unless signature
        raise EncryptionError, '签名验证失败' unless verify(encrypted, signature)

        decrypt(encrypted)
      end

      # ========================================================================
      # 公开 API：简单可逆加密（用于授权密钥等短字符串）
      # ========================================================================

      # 简易加密：适合短字符串（如激活密钥），输出 URL 安全的 Base64
      def simple_encrypt(plaintext)
        key = derive_key[0, 16]  # 取前 16 字节用于简化算法
        xor_encrypted = xor_cipher(plaintext.encode('UTF-8'), key)
        Base64.urlsafe_encode64(xor_encrypted)
      end

      # 简易解密
      def simple_decrypt(encrypted_base64)
        key = derive_key[0, 16]
        raw = Base64.urlsafe_decode64(encrypted_base64)
        xor_cipher(raw, key)
      rescue => e
        raise EncryptionError, "简易解密失败: #{e.message}"
      end

      # ========================================================================
      # 公开 API：哈希（单向，用于密码/密钥校验）
      # ========================================================================

      # SHA-256 哈希（不可逆）
      def hash(data)
        Digest::SHA256.hexdigest(data.to_s)
      end

      # 加盐哈希
      def salted_hash(data, salt = nil)
        salt ||= KEY_SALT_PREFIX
        Digest::SHA256.hexdigest("#{salt}::#{data}")
      end

      # ========================================================================
      # 私有方法
      # ========================================================================

      private

      # 从机器特征派生加密密钥（同一台机器每次派生结果相同）
      def derive_key
        salt = machine_salt
        OpenSSL::KDF.pbkdf2_hmac(
          KEY_SALT_PREFIX,
          salt: salt,
          iterations: PBKDF2_ITERATIONS,
          length: KEY_LENGTH,
          hash: OpenSSL::Digest.new('SHA256')
        )
      end

      # 生成随机 IV
      def random_iv
        OpenSSL::Cipher.new(ALGORITHM).random_iv
      end

      # 基于机器特征生成固定 salt
      # 组合多个硬件/系统特征，确保：
      # 1. 同一台机器重启后 salt 不变（可解密）
      # 2. 不同机器 salt 不同（配置文件不可跨机器使用）
      def machine_salt
        features = [
          ENV['COMPUTERNAME'] || ENV['HOSTNAME'] || 'unknown',
          ENV['PROCESSOR_IDENTIFIER'] || ENV['PROCESSOR'] || 'unknown',
          ENV['USERNAME'] || ENV['USER'] || 'unknown',
          RUBY_PLATFORM,
          RUBY_VERSION
        ].join('|')

        Digest::SHA256.digest(features)[0, 16]
      end

      # XOR 流加密（用于简单可逆加密场景）
      # 注意：此方法强度低于 AES，仅适用于短字符串混淆
      def xor_cipher(data, key)
        key_bytes = key.bytes
        data.bytes.each_with_index.map { |byte, i| byte ^ key_bytes[i % key_bytes.length] }.pack('C*')
      end

      # 常量时间字符串比较（防止时序攻击）
      def secure_compare(a, b)
        return false if a.bytesize != b.bytesize

        l = a.unpack("C#{a.bytesize}")
        r = b.unpack("C#{b.bytesize}")
        res = 0
        l.zip(r) { |x, y| res |= x ^ y }
        res.zero?
      end
    end

    # ============================================================================
    # 自定义异常
    # ============================================================================
    class EncryptionError < StandardError; end
  end
end
