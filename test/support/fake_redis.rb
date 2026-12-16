# Redis de mentira para os testes (não há Redis na máquina de teste): só o que o robô do Tiny usa.
class FakeRedis
  def initialize = @data = {}
  def get(key) = @data[key]

  def set(key, value, nx: false, **)
    return false if nx && @data.key?(key)

    @data[key] = value.to_s
    'OK'
  end

  def del(*keys) = keys.flatten.count { |k| @data.delete(k) }
  def exists?(key) = @data.key?(key)
end
