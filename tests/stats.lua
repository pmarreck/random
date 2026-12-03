-- Standalone statistical sanity checks for ./stats.
-- Samples are streamed from the selected CLI; no sample files are created.

local cli = assert(arg[1], "CLI path required")
local script_dir = arg[0]:match("^(.*)/") or "."
local rounded_normal = dofile(script_dir .. "/rounded_normal_model.lua")
local fast = os.getenv("FAST") == "1"
local raw_count = tonumber(os.getenv("RANDOM_STATS_BYTES")) or (fast and 262144 or 4194304)
local sample_count = tonumber(os.getenv("RANDOM_STATS_SAMPLES")) or (fast and 10000 or 50000)
local skip_true = os.getenv("RANDOM_STATS_SKIP_TRUE") == "1"

assert(raw_count >= 65536 and raw_count == math.floor(raw_count),
  "RANDOM_STATS_BYTES must be an integer >= 65536")
assert(sample_count >= 5000 and sample_count == math.floor(sample_count),
  "RANDOM_STATS_SAMPLES must be an integer >= 5000")

local function quote(text)
  return "'" .. tostring(text):gsub("'", "'\\''") .. "'"
end

local cli_q = quote(cli)

local function command(arguments)
  return cli_q .. " " .. arguments .. " 2>/dev/null"
end

local failures = 0
local checks = 0

local function check(ok, label, detail, quiet)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    if not quiet then
      io.stderr:write(string.format("  FAIL %-28s %s\n", label, detail or ""))
    end
  end
  return ok
end

local popcount, bit_transitions, first_bit, last_bit = {}, {}, {}, {}
for byte = 0, 255 do
  local bits = {}
  local ones = 0
  for shift = 7, 0, -1 do
    local bit = math.floor(byte / 2 ^ shift) % 2
    bits[#bits + 1] = bit
    ones = ones + bit
  end
  local transitions = 0
  for i = 2, 8 do
    if bits[i] ~= bits[i - 1] then transitions = transitions + 1 end
  end
  popcount[byte] = ones
  bit_transitions[byte] = transitions
  first_bit[byte] = bits[1]
  last_bit[byte] = bits[8]
end

local function raw_accumulator()
  local hist = {}
  for i = 0, 255 do hist[i] = 0 end
  return {
    n = 0, hist = hist, ones = 0, transitions = 0,
    previous_byte = nil, previous_bit = nil,
    pair_n = 0, sum_x = 0, sum_y = 0,
    sum_x2 = 0, sum_y2 = 0, sum_xy = 0,
  }
end

local function consume_bytes(state, data)
  for i = 1, #data do
    local byte = data:byte(i)
    state.n = state.n + 1
    state.hist[byte] = state.hist[byte] + 1
    state.ones = state.ones + popcount[byte]
    state.transitions = state.transitions + bit_transitions[byte]
    if state.previous_bit ~= nil and state.previous_bit ~= first_bit[byte] then
      state.transitions = state.transitions + 1
    end
    state.previous_bit = last_bit[byte]
    if state.previous_byte ~= nil then
      local x, y = state.previous_byte, byte
      state.pair_n = state.pair_n + 1
      state.sum_x = state.sum_x + x
      state.sum_y = state.sum_y + y
      state.sum_x2 = state.sum_x2 + x * x
      state.sum_y2 = state.sum_y2 + y * y
      state.sum_xy = state.sum_xy + x * y
    end
    state.previous_byte = byte
  end
end

local function evaluate_raw(name, state, quiet)
  local expected = state.n / 256
  local chi = 0
  local entropy = 0
  for byte = 0, 255 do
    local observed = state.hist[byte]
    local delta = observed - expected
    chi = chi + delta * delta / expected
    if observed > 0 then
      local p = observed / state.n
      entropy = entropy - p * (math.log(p) / math.log(2))
    end
  end
  local chi_z = (chi - 255) / math.sqrt(510)
  local total_bits = state.n * 8
  local ones_z = (state.ones - total_bits / 2) / math.sqrt(total_bits / 4)
  local transition_total = total_bits - 1
  local transition_z = (state.transitions - transition_total / 2) /
    math.sqrt(transition_total / 4)
  local pairs = state.pair_n
  local numerator = pairs * state.sum_xy - state.sum_x * state.sum_y
  local denom_x = pairs * state.sum_x2 - state.sum_x * state.sum_x
  local denom_y = pairs * state.sum_y2 - state.sum_y * state.sum_y
  local serial = numerator / math.sqrt(denom_x * denom_y)
  local serial_limit = 6 / math.sqrt(pairs)

  local before = failures
  check(math.abs(chi_z) <= 6, name .. " byte chi-square",
    string.format("chi2=%.2f z=%.2f", chi, chi_z), quiet)
  check(math.abs(ones_z) <= 6, name .. " monobit",
    string.format("ones-z=%.2f", ones_z), quiet)
  check(math.abs(transition_z) <= 6, name .. " bit transitions",
    string.format("transition-z=%.2f", transition_z), quiet)
  check(math.abs(serial) <= serial_limit, name .. " serial correlation",
    string.format("r=%.6f limit=%.6f", serial, serial_limit), quiet)
  check(entropy >= 7.99, name .. " byte entropy",
    string.format("H=%.6f bits", entropy), quiet)
  if not quiet then
    print(string.format("  %-18s n=%d  chi-z=%+.2f  ones-z=%+.2f  runs-z=%+.2f  r=%+.6f  H=%.6f  %s",
      name, state.n, chi_z, ones_z, transition_z, serial, entropy,
      failures == before and "PASS" or "FAIL"))
  end
  return failures == before
end

local function read_raw(name, arguments)
  local pipe = assert(io.popen(command(arguments), "r"))
  local state = raw_accumulator()
  while state.n < raw_count do
    local data = pipe:read(math.min(65536, raw_count - state.n))
    if not data or #data == 0 then break end
    consume_bytes(state, data)
  end
  local ok = pipe:close()
  check(ok and state.n == raw_count, name .. " exact byte count",
    string.format("expected=%d actual=%d", raw_count, state.n))
  if state.n ~= raw_count then return false end
  return evaluate_raw(name, state, false)
end

local function read_numbers(arguments)
  local pipe = assert(io.popen(command(arguments), "r"))
  local values = {}
  for line in pipe:lines() do
    local value = tonumber(line)
    if not value then
      pipe:close()
      error("non-numeric distribution output: " .. line)
    end
    values[#values + 1] = value
  end
  local ok = pipe:close()
  check(ok and #values == sample_count, "distribution exact count",
    string.format("expected=%d actual=%d", sample_count, #values))
  return values
end

local function moments(values, transform)
  local n, sum = #values, 0
  local mapped = {}
  local support_ok = true
  for i, value in ipairs(values) do
    local transformed, valid
    if transform then
      transformed, valid = transform(value)
    else
      transformed, valid = value, true
    end
    if valid == false or transformed ~= transformed then support_ok = false end
    mapped[i] = transformed
    sum = sum + transformed
  end
  local mean = sum / n
  local m2, m3, m4 = 0, 0, 0
  for _, value in ipairs(mapped) do
    local d = value - mean
    local d2 = d * d
    m2 = m2 + d2
    m3 = m3 + d2 * d
    m4 = m4 + d2 * d2
  end
  local variance = m2 / n
  local skew = m3 / n / variance ^ 1.5
  local kurtosis = m4 / n / (variance * variance) - 3
  return mean, variance, skew, kurtosis, support_ok
end

local function evaluate_normal(name, values, mean_expected, sd_expected, transform, quiet)
  local mean, variance, skew, kurtosis, support = moments(values, transform)
  local n = #values
  local mean_limit = 6 * sd_expected / math.sqrt(n) + 0.000002
  local variance_relative = math.abs(variance - sd_expected ^ 2) / (sd_expected ^ 2)
  local before = failures
  check(support, name .. " support", "invalid transformed value", quiet)
  check(math.abs(mean - mean_expected) <= mean_limit, name .. " mean",
    string.format("mean=%.6f expected=%.6f limit=%.6f", mean, mean_expected, mean_limit), quiet)
  check(variance_relative <= 0.08, name .. " variance",
    string.format("variance=%.6f relative-error=%.4f", variance, variance_relative), quiet)
  check(math.abs(skew) <= 0.20, name .. " skewness", string.format("skew=%.4f", skew), quiet)
  check(math.abs(kurtosis) <= 0.40, name .. " kurtosis", string.format("excess=%.4f", kurtosis), quiet)
  if not quiet then
    print(string.format("  %-18s n=%d  mean=%.5f  sd=%.5f  skew=%+.3f  excess=%+.3f  %s",
      name, n, mean, math.sqrt(variance), skew, kurtosis,
      failures == before and "PASS" or "FAIL"))
  end
  return failures == before
end

local function evaluate_rounded_normal(values, quiet)
  local result = rounded_normal.from_values(values, 0.001)
  local ok = evaluate_normal("rounded N(5,2)", values, 5,
    math.sqrt(rounded_normal.variance), nil, quiet)
  local support_ok = check(result.integer_support == true, "rounded normal integer support",
    result.reason or "noninteger value", quiet)
  local cdf_ok = check(result.ok, "rounded normal CDF",
    string.format("max-error=%.6f envelope=%.6f", result.max_error, result.epsilon), quiet)
  if not quiet then
    print(string.format("  %-18s seven-point CDF error=%.6f envelope=%.6f %s",
      "rounded normal", result.max_error, result.epsilon, cdf_ok and "PASS" or "FAIL"))
  end
  return ok and support_ok and cdf_ok
end

local function evaluate_uniform(values, quiet)
  local hist = {}
  for i = 0, 99 do hist[i] = 0 end
  local support = true
  for _, value in ipairs(values) do
    if value < 0 or value > 99 or value ~= math.floor(value) then
      support = false
    else
      hist[value] = hist[value] + 1
    end
  end
  local expected = #values / 100
  local chi = 0
  for i = 0, 99 do
    local delta = hist[i] - expected
    chi = chi + delta * delta / expected
  end
  local z = (chi - 99) / math.sqrt(198)
  local before = failures
  check(support, "uniform support", "value outside integer [0,99]", quiet)
  check(math.abs(z) <= 6, "uniform chi-square",
    string.format("chi2=%.2f z=%.2f", chi, z), quiet)
  if not quiet then
    print(string.format("  %-18s n=%d  chi2=%.2f  z=%+.2f  %s", "uniform [0,99]",
      #values, chi, z, failures == before and "PASS" or "FAIL"))
  end
  return failures == before
end

local function evaluate_exponential(values, quiet)
  local mean, variance = moments(values)
  local bins = {}
  for i = 1, 10 do bins[i] = 0 end
  local support = true
  for _, value in ipairs(values) do
    if value < 0 then support = false end
    local cdf = 1 - math.exp(-value)
    local bin = math.floor(cdf * 10) + 1
    if bin < 1 then bin = 1 elseif bin > 10 then bin = 10 end
    bins[bin] = bins[bin] + 1
  end
  local expected = #values / 10
  local chi = 0
  for i = 1, 10 do
    local delta = bins[i] - expected
    chi = chi + delta * delta / expected
  end
  local chi_z = (chi - 9) / math.sqrt(18)
  local before = failures
  check(support, "exponential support", "negative value", quiet)
  check(math.abs(mean - 1) <= 6 / math.sqrt(#values), "exponential mean",
    string.format("mean=%.6f", mean), quiet)
  check(math.abs(variance - 1) <= 0.15, "exponential variance",
    string.format("variance=%.6f", variance), quiet)
  check(math.abs(chi_z) <= 6, "exponential CDF deciles",
    string.format("chi2=%.2f z=%.2f", chi, chi_z), quiet)
  if not quiet then
    print(string.format("  %-18s n=%d  mean=%.5f  var=%.5f  decile-z=%+.2f  %s",
      "exponential(1)", #values, mean, variance, chi_z,
      failures == before and "PASS" or "FAIL"))
  end
  return failures == before
end

local function evaluate_poisson(values, quiet)
  local mean, variance = moments(values)
  local support = true
  for _, value in ipairs(values) do
    if value < 0 or value ~= math.floor(value) then support = false end
  end
  local before = failures
  check(support, "poisson support", "negative or non-integer value", quiet)
  check(math.abs(mean - 5) <= 6 * math.sqrt(5 / #values), "poisson mean",
    string.format("mean=%.6f", mean), quiet)
  check(math.abs(variance - 5) <= 0.12 * 5, "poisson variance",
    string.format("variance=%.6f", variance), quiet)
  if not quiet then
    print(string.format("  %-18s n=%d  mean=%.5f  var=%.5f  %s", "poisson(5)",
      #values, mean, variance, failures == before and "PASS" or "FAIL"))
  end
  return failures == before
end

local function evaluate_beta(values, alpha, beta_parameter, label, quiet)
  local expected_mean = alpha / (alpha + beta_parameter)
  local expected_variance = alpha * beta_parameter /
    ((alpha + beta_parameter) ^ 2 * (alpha + beta_parameter + 1))
  local mean, variance = moments(values)
  local support = true
  for _, value in ipairs(values) do
    if value < 0 or value > 1 then support = false end
  end
  local before = failures
  check(support, "beta support", "value outside [0,1]", quiet)
  check(math.abs(mean - expected_mean) <= 6 * math.sqrt(expected_variance / #values),
    "beta mean", string.format("mean=%.6f expected=%.6f", mean, expected_mean), quiet)
  check(math.abs(variance - expected_variance) <= expected_variance * 0.12,
    "beta variance", string.format("variance=%.6f expected=%.6f", variance, expected_variance), quiet)
  if not quiet then
    print(string.format("  %-18s n=%d  mean=%.5f  var=%.5f  %s", label,
      #values, mean, variance, failures == before and "PASS" or "FAIL"))
  end
  return failures == before
end

-- Independent ideal CDFs at normalized points t=rate*x: Gamma(2) has a
-- closed form; Gamma(1/2) is erf(sqrt(t)). The latter series is evaluated
-- only for t<=4, where 32 terms give ample accuracy for sampling tests.
local function gamma_cdf(shape, t)
  if shape == 2 then return 1 - math.exp(-t) * (1 + t) end
  assert(shape == 0.5 and t <= 4)
  local sum, term = 1, 1
  for k = 1, 32 do
    term = term * (-t / k)
    sum = sum + term / (2*k + 1)
  end
  return (2 * math.sqrt(t / math.pi)) * sum
end

local function evaluate_gamma(values, shape, rate, quiet)
  local before, n = failures, #values
  if n == 0 then return false end
  local mean, variance, _, _, support = moments(values, function(v)
    return v, v >= 0 and v < math.huge
  end)
  local mu, var = shape / rate, shape / (rate * rate)
  check(support, "Gamma support", "non-finite or negative output", quiet)
  check(math.abs(mean - mu) <= 6 * math.sqrt(var / n),
    "Gamma mean", string.format("mean=%.6f expected=%.6f", mean, mu), quiet)
  check(math.abs(variance - var) <= 6 * var * math.sqrt((2 + 6/shape) / n),
    "Gamma variance", string.format("variance=%.6f expected=%.6f", variance, var), quiet)
  local max_z = 0
  for _, t in ipairs(shape == 2 and {0.25, 0.5, 1, 2, 4, 8} or {0.015625, 0.0625, 0.25, 0.5, 1, 2, 4}) do
    local observed = 0
    for _, v in ipairs(values) do
      if v * rate <= t then observed = observed + 1 end
    end
    local p = gamma_cdf(shape, t)
    max_z = math.max(max_z, math.abs(observed - n*p) / math.sqrt(n*p*(1-p)))
  end
  check(max_z <= 6, "Gamma analytic CDF", string.format("max |z|=%.3f", max_z), quiet)
  if not quiet then
    print(string.format("  Gamma(%g,%g)  n=%d  mean=%.5f  var=%.5f  max CDF |z|=%.3f  %s",
      shape, rate, n, mean, variance, max_z, failures == before and "PASS" or "FAIL"))
  end
  return failures == before
end

local function evaluate_weibull(values, shape, scale, quiet)
  local before, n = failures, #values
  if n == 0 then return false end
  local mean, variance, _, _, support = moments(values, function(v)
    return v, v >= 0 and v < math.huge
  end)
  check(support, "Weibull support", "non-finite or negative output", quiet)
  -- Check the CDF F(x)=1-exp(-(x/scale)^shape) at fixed cumulative-hazard
  -- levels. This uses host floating point, not the fixed-point sampler.
  local max_z = 0
  for _, t in ipairs({0.0625, 0.125, 0.25, 0.5, 1, 2, 4, 6}) do
    local x, p, observed = scale * t^(1/shape), 1 - math.exp(-t), 0
    for _, value in ipairs(values) do
      if value <= x then observed = observed + 1 end
    end
    max_z = math.max(max_z, math.abs(observed - n*p) / math.sqrt(n*p*(1-p)))
  end
  check(max_z <= 6, "Weibull analytic CDF", string.format("max |z|=%.3f", max_z), quiet)
  if not quiet then
    print(string.format("  Weibull(%g,%g)  n=%d  mean=%.5f  var=%.5f  max CDF |z|=%.3f  %s",
      shape, scale, n, mean, variance, max_z, failures == before and "PASS" or "FAIL"))
  end
  return failures == before
end

local function evaluate_pareto(values, shape, scale, quiet)
  local before, n, support = failures, #values, true
  if n == 0 then return false end
  for _, value in ipairs(values) do
    support = support and value >= scale and value < math.huge
  end
  check(support, "Pareto support", "non-finite output or value below scale", quiet)
  local max_z = 0
  for _, survival in ipairs({0.95, 0.8, 0.5, 0.25, 0.10, 0.05, 0.01}) do
    local x, observed = scale * survival ^ (-1 / shape), 0
    for _, value in ipairs(values) do
      if value > x then observed = observed + 1 end
    end
    max_z = math.max(max_z, math.abs(observed - n*survival) / math.sqrt(n*survival*(1-survival)))
  end
  check(max_z <= 6, "Pareto analytic survival", string.format("max |z|=%.3f", max_z), quiet)
  if not quiet then
    print(string.format("  Pareto(%g,%g)  n=%d  max survival |z|=%.3f  %s",
      shape, scale, n, max_z, failures == before and "PASS" or "FAIL"))
  end
  return failures == before
end

local function evaluate_zipf(values, shape, ranks, quiet)
  local before, n, support = failures, #values, true
  if n == 0 then return false end
  local histogram, weight_sum = {}, 0
  for rank = 1, ranks do weight_sum = weight_sum + rank ^ (-shape) end
  for _, value in ipairs(values) do
    if value >= 1 and value <= ranks and value == math.floor(value) then
      histogram[value] = (histogram[value] or 0) + 1
    else support = false end
  end
  check(support, "finite Zipf support", "output must be a whole rank from 1 through N", quiet)
  local known_mass, cumulative, max_z = 0, 0, 0
  for rank = 1, ranks - 1 do
    known_mass = known_mass + rank ^ (-shape)
    cumulative = cumulative + (histogram[rank] or 0)
    local p = known_mass / weight_sum
    if n * math.min(p, 1 - p) >= 20 then
      max_z = math.max(max_z, math.abs(cumulative - n*p) / math.sqrt(n*p*(1-p)))
    end
  end
  check(max_z <= 6, "finite Zipf analytic CDF", string.format("max |z|=%.3f", max_z), quiet)
  if not quiet then
    print(string.format("  Zipf(%g,%d)  n=%d  max CDF |z|=%.3f  %s",
      shape, ranks, n, max_z, failures == before and "PASS" or "FAIL"))
  end
  return failures == before
end

-- Compute reference masses directly, independently of dyadic proposals and
-- the sorted anchor construction in the production samplers.
local function evaluate_fuzz(values, lo, hi, edge, quiet)
  local before, n = failures, #values
  if n == 0 then return false end
  local counts, weights, anchors, anchor_count = {}, {}, {}, 0
  local support, total = true, 0
  for _, value in ipairs(values) do
    if value < lo or value > hi or value % 1 ~= 0 then support = false
    else counts[value] = (counts[value] or 0) + 1 end
  end
  check(support, "fuzzing integer support", "value outside requested inclusive integer range", quiet)
  if edge then
    for k = lo, hi do
      local is_anchor = k == lo or k == hi or k == 0
      for e = 0, 16 do
        if math.abs(math.abs(k) - 2 ^ e) <= 1 then is_anchor = true; break end
      end
      if is_anchor then anchors[k] = true; anchor_count = anchor_count + 1 end
    end
  end
  for k = lo, hi do
    local mass = edge and (0.5 / (hi - lo + 1) + (anchors[k] and 0.5 / anchor_count or 0)) or (1 / k)
    weights[k], total = mass, total + mass
  end
  local cdf, observed, worst = 0, 0, 0
  for k = lo, hi - 1 do
    cdf, observed = cdf + weights[k] / total, observed + (counts[k] or 0)
    if n * math.min(cdf, 1-cdf) >= 20 then
      worst = math.max(worst, math.abs(observed-n*cdf) / math.sqrt(n*cdf*(1-cdf)))
    end
  end
  local kind = edge and "Edge-biased" or "Log-uniform"
  check(worst <= 6, kind .. " ideal CDF", string.format("max |z|=%.3f", worst), quiet)
  if not quiet then
    print(string.format("  %s(%d..%d)  n=%d  max CDF |z|=%.3f  %s",
      kind, lo, hi, n, worst, failures == before and "PASS" or "FAIL"))
  end
  return failures == before
end

-- Relative ideal PMF evaluated outward from the mode, not from the beta
-- splitter or its Bernoulli draws. Starting at the mode avoids tail underflow.
local function evaluate_binomial(values, trials, p, quiet)
  local before, n = failures, #values
  if n == 0 then return false end
  local hist, support = {}, true
  for _, value in ipairs(values) do
    if value < 0 or value > trials or math.floor(value) ~= value then support = false
    else hist[value] = (hist[value] or 0) + 1 end
  end
  check(support, "binomial integer support", "output outside integer 0..trials", quiet)
  local mode, odds = math.floor((trials + 1)*p), p/(1-p)
  local weights, total = {[mode] = 1}, 1
  for k = mode - 1, 0, -1 do
    weights[k] = weights[k+1]*(k+1)/((trials-k)*odds)
    total = total + weights[k]
  end
  for k = mode + 1, trials do
    weights[k] = weights[k-1]*(trials-k+1)*odds/k
    total = total + weights[k]
  end
  local cumulative, observed, worst = 0, 0, 0
  for k = 0, trials-1 do
    cumulative, observed = cumulative + weights[k], observed + (hist[k] or 0)
    local probability = cumulative/total
    if n*math.min(probability,1-probability) >= 20 then
      worst = math.max(worst, math.abs(observed-n*probability)/math.sqrt(n*probability*(1-probability)))
    end
  end
  check(worst <= 6, "binomial ideal CDF", string.format("max |z|=%.3f", worst), quiet)
  if not quiet then
    print(string.format("  Binomial(%d,%g)  n=%d  max CDF |z|=%.3f  %s",
      trials, p, n, worst, failures == before and "PASS" or "FAIL"))
  end
  return failures == before
end

-- t = sqrt(df) tan(theta) turns the reference integral into a finite cosine
-- integral. This does not sample, reuse Gamma or normal code, or estimate
-- moments (which do not exist for the Cauchy case).
local function student_integral(theta, exponent)
  local panels = 2048
  local width = theta / panels
  local sum = 1 + math.cos(theta)^exponent
  for k = 1, panels-1 do sum = sum + (k % 2 == 0 and 2 or 4)*math.cos(k*width)^exponent end
  return sum*width/3
end

local function evaluate_student(values, df, location, scale, quiet)
  local before, n, finite = failures, #values, true
  if n == 0 then return false end
  for _, value in ipairs(values) do finite = finite and math.abs(value) < math.huge end
  check(finite, "Student-t finite samples", nil, quiet)
  local worst, normalization = 0, df == 1 and math.pi/2 or student_integral(math.pi/2, df-1)
  for _, z in ipairs({-10,-5,-3,-2,-1,-0.5,0,0.5,1,2,3,5,10}) do
    local angle = math.atan(math.abs(z) / math.sqrt(df))
    local area = df == 1 and angle or student_integral(angle, df-1)
    local probability = 0.5 + (z < 0 and -area or area)/(2*normalization)
    if n*math.min(probability, 1-probability) >= 20 then
      local observed, x = 0, location + scale*z
      for _, value in ipairs(values) do if value <= x then observed = observed + 1 end end
      worst = math.max(worst, math.abs(observed-n*probability)/math.sqrt(n*probability*(1-probability)))
    end
  end
  local name = df == 1 and "Cauchy" or ("Student-t(%g)"):format(df)
  check(worst <= 6, name .. " ideal CDF", string.format("max |z|=%.3f", worst), quiet)
  if not quiet then
    print(string.format("  %s  location=%g  scale=%g  n=%d  max CDF |z|=%.3f  %s",
      name, location, scale, n, worst, failures == before and "PASS" or "FAIL"))
  end
  return failures == before
end

-- This oracle uses the ideal PMF/survival law, not the block sampler's math.
local function evaluate_geometric(values, p, quiet)
  local mean, variance = moments(values)
  local bins, survivors, support = {}, {}, true
  for k = 0, 9 do bins[k] = 0 end
  for _, boundary in ipairs({1,4,5,9}) do survivors[boundary] = 0 end
  for _, value in ipairs(values) do
    if value < 0 or value ~= math.floor(value) then support = false
    else bins[math.min(value, 9)] = bins[math.min(value, 9)] + 1 end
    for boundary in pairs(survivors) do
      if value >= boundary then survivors[boundary] = survivors[boundary] + 1 end
    end
  end
  local n, chi = #values, 0
  local before = failures
  check(support, "geometric support", "negative/fractional count", quiet)
  check(math.abs(mean - (1-p)/p) <= 6 * math.sqrt((1-p)/(p*p*n)),
    "geometric mean", string.format("mean=%.6f", mean), quiet)
  check(math.abs(variance - (1-p)/(p*p)) <= 0.20 * (1-p)/(p*p),
    "geometric variance", string.format("var=%.6f", variance), quiet)
  for k = 0, 9 do
    local expected = n * (k == 9 and (1-p)^9 or p*(1-p)^k)
    chi = chi + (bins[k] - expected)^2/expected
  end
  check(math.abs((chi-9)/math.sqrt(18)) <= 6, "geometric PMF bins",
    string.format("chi2=%.3f", chi), quiet)
  for boundary, observed in pairs(survivors) do
    local probability = (1-p)^boundary
    check(math.abs(observed/n-probability) <= 6*math.sqrt(probability*(1-probability)/n),
      "geometric survival " .. boundary, string.format("observed=%.6f", observed/n), quiet)
  end
  local conditional = survivors[9]/math.max(1,survivors[4])
  local target = (1-p)^5
  check(math.abs(conditional-target) <= 6*math.sqrt(target*(1-target)/math.max(1,survivors[4])),
    "geometric memorylessness", string.format("conditional=%.6f", conditional), quiet)
  if not quiet then
    print(string.format("  %-18s n=%d mean=%.5f var=%.5f chi2=%.2f %s",
      "geometric(" .. p .. ")", n, mean, variance, chi, failures == before and "PASS" or "FAIL"))
  end
  return failures == before
end

local function evaluate_tiny_geometric()
  local pipe = assert(io.popen(command(string.format(
    "--seed 81010 --geometric --probability 1e-20 --count %d", sample_count)), "r"))
  local scaled, odd, count = {}, 0, 0
  for line in pipe:lines() do
    assert(line:match("^%d+$"), "malformed arbitrary geometric count")
    count = count + 1
    scaled[count] = assert(tonumber(line)) * 1e-20
    -- Inspect the exact decimal last digit BEFORE the statistical double
    -- conversion; otherwise all counts beyond binary64 can look even.
    odd = odd + tonumber(line:sub(-1)) % 2
  end
  check(pipe:close() and count == sample_count, "tiny geometric count", tostring(count))
  local ok = evaluate_exponential(scaled, false)
  check(math.abs(odd-count/2) <= 6*math.sqrt(count/4), "tiny geometric low-bit parity",
    string.format("odd=%d/%d", odd,count))
  print(string.format("  %-18s exact decimal parity odd=%d/%d", "geometric(1e-20)", odd,count))
  return ok
end

print(string.format("sample sizes: raw=%d bytes/stream, distributions=%d values", raw_count, sample_count))
print("raw streams:")
read_raw("BLAKE3 seed 42", string.format("-d --seed 42 -b -c %d", raw_count))
if not skip_true then
  read_raw("OS CSPRNG", string.format("-b -c %d", raw_count))
end

print("distribution shapes (fixed seeds):")
local uniform = read_numbers(string.format("-d --seed 81001 -c %d 0..99", sample_count))
evaluate_uniform(uniform, false)
local normal = read_numbers(string.format(
  "-d --seed 81002 -n --mean 5 --stddev 2 -c %d", sample_count))
evaluate_rounded_normal(normal, false)
local exponential = read_numbers(string.format(
  "-d --seed 81003 --exponential -c %d", sample_count))
evaluate_exponential(exponential, false)
local poisson = read_numbers(string.format(
  "-d --seed 81004 --poisson --lambda 5 -c %d", sample_count))
evaluate_poisson(poisson, false)
local lognormal = read_numbers(string.format(
  "-d --seed 81005 --log-normal --mean 0 --stddev 1 -c %d", sample_count))
evaluate_normal("log-normal logs", lognormal, 0, 1, function(value)
  if value <= 0 then return 0 / 0, false end
  return math.log(value), true
end, false)
local beta = read_numbers(string.format(
  "-d --seed 81006 --beta 5 --alpha 2 -c %d", sample_count))
evaluate_beta(beta, 2, 5, "beta(2,5)", false)
local beta_u = read_numbers(string.format(
  "-d --seed 81007 --beta 0.75 --alpha 0.5 -c %d", sample_count))
evaluate_beta(beta_u, 0.5, 0.75, "beta(0.5,0.75)", false)
for index, pair in ipairs({{2, 0.75}, {0.5, 2.5}}) do
  local shape, rate = pair[1], pair[2]
  evaluate_gamma(read_numbers(string.format(
    "--seed %d --gamma=%g --rate=%g --count %d", 81010 + index, shape, rate, sample_count)), shape, rate, false)
end
for index, pair in ipairs({{2, 3}, {0.5, 1.25}}) do
  local shape, scale = pair[1], pair[2]
  evaluate_weibull(read_numbers(string.format(
    "--seed %d --weibull=%g --scale=%g --count %d", 81012 + index, shape, scale, sample_count)), shape, scale, false)
end
for index, pair in ipairs({{2, 3}, {1.125, 0.5}}) do
  local shape, scale = pair[1], pair[2]
  evaluate_pareto(read_numbers(string.format(
    "--seed %d --pareto=%g --scale=%g --count %d", 81014 + index, shape, scale, sample_count)), shape, scale, false)
end
for index, pair in ipairs({{1, 59}, {1.75, 997}}) do
  local shape, ranks = pair[1], pair[2]
  evaluate_zipf(read_numbers(string.format(
    "--seed %d --zipf=%g --ranks=%d --count %d", 81016 + index, shape, ranks, sample_count)), shape, ranks, false)
end
for index, pair in ipairs({{12, 0.75}, {625, 0.27}}) do
  local trials, p = pair[1], pair[2]
  evaluate_binomial(read_numbers(string.format(
    "--seed %d --binomial=%d --probability=%g --count %d", 81018 + index, trials, p, sample_count)), trials, p, false)
end
evaluate_student(read_numbers(string.format("--seed 81021 --cauchy --location=-2 --scale=3 --count %d",
  sample_count)), 1, -2, 3, false)
for index, pair in ipairs({{2.5, 3}, {7.5, 0.5}}) do
  local df, scale = pair[1], pair[2]
  evaluate_student(read_numbers(string.format(
    "--seed %d --student-t=%g --scale=%g --count %d", 81021 + index, df, scale, sample_count)), df, 0, scale, false)
end
for index, p in ipairs({0.25,0.5}) do
  evaluate_geometric(read_numbers(string.format(
    "--seed %d --geometric --probability %s --count %d", 81007+index,p,sample_count)), p, false)
end
evaluate_tiny_geometric()
evaluate_fuzz(read_numbers(string.format("--seed 81024 --edge-biased -37..119 --count %d", sample_count)), -37, 119, true, false)
evaluate_fuzz(read_numbers(string.format("--seed 81025 --log-uniform 3..999 --count %d", sample_count)), 3, 999, false, false)
evaluate_fuzz(read_numbers(string.format("--seed 81026 --log-uniform 1023..1025 --count %d", sample_count)), 1023, 1025, false, false)

-- Mechanically falsifiable controls: each synthetic defect is chosen so its
-- mean can look plausible while its missing entropy/variance must be caught.
local controls_before = failures
local control_checks_before = checks
local control_failures, control_count = 0, 0
local function expect_rejected(ok)
  control_count = control_count + 1
  if ok then control_failures = control_failures + 1 end
end
local zero_state = raw_accumulator()
consume_bytes(zero_state, string.rep("\0", 65536))
local before = failures
expect_rejected(evaluate_raw("all-zero control", zero_state, true))
failures = before
local constant_uniform, constant_normal, constant_exp, constant_poisson = {}, {}, {}, {}
local constant_lognormal, constant_beta = {}, {}
local constant_geometric, constant_gamma, constant_weibull = {}, {}, {}
local constant_pareto, constant_zipf = {}, {}
local constant_binomial, constant_student = {}, {}
for i = 1, 5000 do
  constant_uniform[i] = 0
  constant_normal[i] = 5
  constant_exp[i] = 1
  constant_poisson[i] = 5
  constant_lognormal[i] = 1
  constant_beta[i] = 2 / 7
  constant_geometric[i] = 3
  constant_gamma[i] = 2 / 0.75
  constant_weibull[i] = 3 * math.sqrt(math.pi) / 2
  constant_pareto[i] = 6
  constant_zipf[i] = 12
  constant_binomial[i] = 9
  constant_student[i] = 0
end
before = failures; expect_rejected(evaluate_uniform(constant_uniform, true)); failures = before
before = failures; expect_rejected(evaluate_rounded_normal(constant_normal, true)); failures = before
before = failures; expect_rejected(evaluate_exponential(constant_exp, true)); failures = before
before = failures; expect_rejected(evaluate_poisson(constant_poisson, true)); failures = before
before = failures; expect_rejected(evaluate_normal("constant log-normal logs", constant_lognormal, 0, 1,
  function(value) return math.log(value), value > 0 end, true)); failures = before
before = failures; expect_rejected(evaluate_beta(constant_beta, 2, 5, "constant beta", true)); failures = before
before = failures; expect_rejected(evaluate_geometric(constant_geometric, 0.25, true)); failures = before
before = failures; expect_rejected(evaluate_gamma(constant_gamma, 2, 0.75, true)); failures = before
before = failures; expect_rejected(evaluate_weibull(constant_weibull, 2, 3, true)); failures = before
before = failures; expect_rejected(evaluate_pareto(constant_pareto, 2, 3, true)); failures = before
before = failures; expect_rejected(evaluate_zipf(constant_zipf, 1, 59, true)); failures = before
before = failures; expect_rejected(evaluate_binomial(constant_binomial, 12, 0.75, true)); failures = before
before = failures; expect_rejected(evaluate_student(constant_student, 1, 0, 1, true)); failures = before
before = failures; expect_rejected(evaluate_student(constant_student, 7.5, 0, 1, true)); failures = before
before = failures; expect_rejected(evaluate_fuzz(constant_uniform, -37, 119, true, true)); failures = before
before = failures; expect_rejected(evaluate_fuzz(constant_zipf, 3, 999, false, true)); failures = before
checks = control_checks_before + control_count
failures = controls_before
check(control_failures == 0, "known-bad sensitivity controls",
  string.format("%d/%d bad generators escaped", control_failures, control_count))
print(string.format("  %-18s all-zero raw + %d constant-shaped distributions rejected  %s",
  "sensitivity", control_count - 1, control_failures == 0 and "PASS" or "FAIL"))

if failures > 0 then
  io.stderr:write(string.format("stats FAILED: %d of %d checks failed\n", failures, checks))
  os.exit(1)
end
print(string.format("stats PASSED: %d sanity/sensitivity checks", checks))
