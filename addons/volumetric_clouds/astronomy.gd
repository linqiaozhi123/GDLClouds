@tool
extends RefCounted
## 地平坐标系，+X 朝东，+Y 朝上，-Z 朝北。经纬度使用角度，东经和北纬为正。
## 返回从观察者指向天体的单位向量。适合游戏光照，不含大气折射或地形遮挡。

const J2000_UNIX := 946728000.0
const DAY := 86400.0
const CENTURY := DAY * 36525.0
const EARTH_RADIUS_KM := 6378.137
const EARTH_E2 := 0.00669438
const AU_KM := 149597870.7
const TT_OFFSET := 69.2


static func days_in_month(year: int, month: int) -> int:
	match clampi(month, 1, 12):
		2:
			return 29 if year % 4 == 0 and (year % 100 != 0 or year % 400 == 0) else 28
		4, 6, 9, 11:
			return 30
		_:
			return 31


## 将当地公历时间转换为 UTC 秒。时区为小时数，可用 5.5、5.75 等小数。
## 切换年月时把无效日期限制在当月内。夏令时由调用方计入时区偏移。
static func local_to_utc(year: int, month: int, day: int, hour: int, minute: int, utc_offset: float) -> float:
	var local := Time.get_unix_time_from_datetime_dict({
		"year": year, "month": clampi(month, 1, 12),
		"day": clampi(day, 1, days_in_month(year, month)),
		"hour": clampi(hour, 0, 23), "minute": clampi(minute, 0, 59), "second": 0,
	})
	return float(local) - utc_offset * 3600.0


## 地方平恒星时（弧度，0 到 2π），用于按日期和经度旋转星空。
static func sidereal_angle(unix_utc: float, longitude: float) -> float:
	var days := (unix_utc - J2000_UNIX) / DAY
	var t := days / 36525.0
	var gmst := 280.46061837 + 360.98564736629 * days + t * t * (0.000387933 - t / 38710000.0)
	return _rad(gmst + longitude)


static func _rad(degrees: float) -> float:
	return deg_to_rad(fposmod(degrees, 360.0))


static func _obliquity(t: float) -> float:
	return deg_to_rad(23.43929111 - t * (0.013004167 + t * (0.000000164 - 0.000000504 * t)))


# 用赤纬和时角直接得到地平向量，避免极区和天顶的方位角奇点。
static func _horizontal(dec: float, ha: float, lat: float) -> Vector3:
	var equator := cos(dec) * cos(ha)
	return Vector3(
		-cos(dec) * sin(ha),
		sin(dec) * sin(lat) + equator * cos(lat),
		equator * sin(lat) - sin(dec) * cos(lat)
	)


## NOAA 太阳位置近似。时差修正使当地正午随季节、经度和时区变化。
static func sun_direction(unix_utc: float, latitude: float, longitude: float) -> Vector3:
	return _sun_position_au(unix_utc, latitude, longitude).normalized()


# 地心日向量，以天文单位表示。月面入射光需要太阳距离和方位。
static func _sun_position_au(unix_utc: float, latitude: float, longitude: float) -> Vector3:
	var t := (unix_utc - J2000_UNIX) / CENTURY
	var mean_lon := _rad(280.46646 + t * (36000.76983 + 0.0003032 * t))
	var m := _rad(357.52911 + t * (35999.05029 - 0.0001537 * t))
	var e := 0.016708634 - t * (0.000042037 + 0.0000001267 * t)
	var center := (
		sin(m) * (1.914602 - t * (0.004817 + 0.000014 * t))
		+ sin(2.0 * m) * (0.019993 - t * 0.000101) + sin(3.0 * m) * 0.000289
	)
	var node := _rad(125.04 - 1934.136 * t)
	var lon := mean_lon + deg_to_rad(center - 0.00569 - 0.00478 * sin(node))
	var tilt := _obliquity(t) + deg_to_rad(0.00256 * cos(node))
	var dec := asin(sin(tilt) * sin(lon))
	var y := pow(tan(tilt * 0.5), 2.0)
	var equation := (
		y * sin(2.0 * mean_lon) - 2.0 * e * sin(m)
		+ 4.0 * e * y * sin(m) * cos(2.0 * mean_lon)
		- 0.5 * y * y * sin(4.0 * mean_lon) - 1.25 * e * e * sin(2.0 * m)
	)
	var ha := TAU * (fposmod(unix_utc, DAY) / DAY - 0.5) + deg_to_rad(longitude) + equation
	var distance := 1.000001018 * (1.0 - e * e) / (1.0 + e * cos(m + deg_to_rad(center)))
	return distance * _horizontal(dec, ha, deg_to_rad(latitude))


## Meeus 月球周期项的截断近似。黄经、黄纬和地月距离均随日期变化。
## 使用现代日期的近似 TT−UTC，按海平面观察者位置修正地平视差。
static func moon_direction(unix_utc: float, latitude: float, longitude: float) -> Vector3:
	var t := (unix_utc + TT_OFFSET - J2000_UNIX) / CENTURY
	var phi := deg_to_rad(latitude)
	return (_moon_position_km(t, sidereal_angle(unix_utc, longitude), phi) - _observer_km(phi)).normalized()


## 站心月向量和距离、月面指向太阳的单位向量、相对 1 AU 的太阳辐照度及月面旋角。
## 旋角为弧度，从盘面正上方沿顺时针到月球北极。用月轴平均倾角近似，未模拟物理天平动。
static func lunar_state(unix_utc: float, latitude: float, longitude: float) -> Dictionary:
	var t := (unix_utc + TT_OFFSET - J2000_UNIX) / CENTURY
	var sidereal := sidereal_angle(unix_utc, longitude)
	var phi := deg_to_rad(latitude)
	var moon := _moon_position_km(t, sidereal, phi)
	var to_moon := moon - _observer_km(phi)
	var direction := to_moon.normalized()
	var to_sun := _sun_position_au(unix_utc, latitude, longitude) - moon / AU_KM
	var pole := _lunar_pole(t, sidereal, phi)
	# 与 compose.glsl 相同的盘面基底，天顶附近改用北方作参考。
	var up := Vector3.FORWARD if absf(direction.y) > .9999 else Vector3.UP
	var right := direction.cross(up).normalized()
	up = right.cross(direction)
	return {
		"direction": direction,
		"sun_direction": to_sun.normalized(),
		"distance_km": to_moon.length(),
		"texture_angle": atan2(pole.dot(right), pole.dot(up)),
		"solar_flux": 1.0 / to_sun.length_squared(),
	}


static func _observer_km(phi: float) -> Vector3:
	var q := sqrt(1.0 - EARTH_E2 * sin(phi) * sin(phi))
	return EARTH_RADIUS_KM * Vector3(0.0, q, EARTH_E2 * sin(phi) * cos(phi) / q)


# 卡西尼定律近似：月轴与轨道法线分处黄极两侧。先转换到赤道坐标，再到当地地平系。
static func _lunar_pole(t: float, sidereal: float, phi: float) -> Vector3:
	var node := _rad(125.0445479 + t * (-1934.1362891 + t * (0.0020754 + t / 467441.0)))
	var inclination := deg_to_rad(1.54242)
	var tilt := _obliquity(t)
	var x := -sin(inclination) * sin(node)
	var y := sin(inclination) * cos(node) * cos(tilt) - cos(inclination) * sin(tilt)
	var z := sin(inclination) * cos(node) * sin(tilt) + cos(inclination) * cos(tilt)
	return _horizontal(asin(z), sidereal - atan2(y, x), phi)


static func _moon_position_km(t: float, sidereal: float, phi: float) -> Vector3:
	var mean_lon := _rad(218.3164477 + t * (481267.88123421 - 0.0015786 * t))
	var d := _rad(297.8501921 + t * (445267.1114034 - 0.0018819 * t))
	var m := _rad(357.5291092 + t * (35999.0502909 - 0.0001536 * t))
	var a := _rad(134.9633964 + t * (477198.8675055 + 0.0087414 * t))
	var f := _rad(93.272095 + t * (483202.0175233 - 0.0036539 * t))
	var e := 1.0 - t * (0.002516 + 0.0000074 * t)
	var d2 := 2.0 * d
	var lon := mean_lon + deg_to_rad(
		6.288774 * sin(a) + 1.274027 * sin(d2 - a) + 0.658314 * sin(d2)
		+ 0.213618 * sin(2.0 * a) - 0.185116 * e * sin(m) - 0.114332 * sin(2.0 * f)
		+ 0.058793 * sin(d2 - 2.0 * a) + 0.057066 * e * sin(d2 - m - a)
		+ 0.053322 * sin(d2 + a) + 0.045758 * e * sin(d2 - m)
		- 0.040923 * e * sin(m - a) - 0.03472 * sin(d) - 0.030383 * e * sin(m + a)
		+ 0.015327 * sin(d2 - 2.0 * f) - 0.012528 * sin(a + 2.0 * f)
		+ 0.01098 * sin(a - 2.0 * f) + 0.010675 * sin(2.0 * d2 - a)
		+ 0.010034 * sin(3.0 * a) + 0.008548 * sin(2.0 * d2 - 2.0 * a)
		- 0.007888 * e * sin(d2 + m - a) - 0.006766 * e * sin(d2 + m)
	)
	var lat := deg_to_rad(
		5.128122 * sin(f) + 0.280602 * sin(a + f) + 0.277693 * sin(a - f)
		+ 0.173237 * sin(d2 - f) + 0.055413 * sin(d2 - a + f)
		+ 0.046271 * sin(d2 - a - f) + 0.032573 * sin(d2 + f)
		+ 0.017198 * sin(2.0 * a + f) + 0.009266 * sin(d2 + a - f)
		+ 0.008822 * sin(2.0 * a - f) + 0.008216 * e * sin(d2 - m - f)
		+ 0.004324 * sin(d2 - 2.0 * a - f) + 0.0042 * sin(d2 + a + f)
		- 0.003359 * e * sin(d2 + m - f) + 0.002463 * e * sin(d2 - m - a + f)
	)
	var distance := (
		385000.56 - 20905.355 * cos(a) - 3699.111 * cos(d2 - a) - 2955.968 * cos(d2)
		- 569.925 * cos(2.0 * a) + 48.888 * e * cos(m) - 3.149 * cos(2.0 * f)
		+ 246.158 * cos(d2 - 2.0 * a) - 152.138 * e * cos(d2 - m - a)
		- 170.733 * cos(d2 + a) - 204.586 * e * cos(d2 - m)
	)
	var tilt := _obliquity(t)
	var ra := atan2(sin(lon) * cos(tilt) - tan(lat) * sin(tilt), cos(lon))
	var dec := asin(sin(lat) * cos(tilt) + cos(lat) * sin(tilt) * sin(lon))
	return distance * _horizontal(dec, sidereal - ra, phi)
